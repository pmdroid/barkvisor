import Foundation
import GRDB

// MARK: - VMLifecycleService

public enum VMLifecycleService {
    // MARK: - Create VM

    public static func createVM(
        params: CreateVMParams,
        db: DatabasePool,
        backgroundTasks: BackgroundTaskManager,
    ) async throws -> CreateVMResult {
        try await validateCreateVMInputs(params: params, db: db)

        let now = iso8601.string(from: Date())
        let requestedID = params.id?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let vmID = requestedID.isEmpty ? UUID().uuidString : requestedID

        if !requestedID.isEmpty {
            if let completed = try await completePlaceholderIfNeeded(
                params: params, vmID: vmID, now: now, db: db, backgroundTasks: backgroundTasks,
            ) {
                return completed
            }
        }

        let bootDisk = try await resolveBootDisk(
            params: params, vmID: vmID, vmName: params.name, now: now, db: db,
        )

        let macAddress = MACAddress.generateQemu()
        let cloudInitPath = try resolveCloudInitPath(
            params: params, vmID: vmID, isCloudImageMode: bootDisk.isCloudImageMode,
            macAddress: macAddress,
        )

        let isoIdsJSON = try await resolveISOIds(params: params, db: db)

        let vm = buildVM(
            id: vmID, params: params, now: now,
            bootDisk: bootDisk, cloudInitPath: cloudInitPath,
            isoIdsJSON: isoIdsJSON,
            macAddress: macAddress,
        )

        // The durable clone record is accepted *before* the row reaches `provisioning`, so a
        // daemon death at any later point leaves a record the next startup resumes.
        var provision: AcceptedProvision?
        if bootDisk.isCloudImageMode {
            let destPath = bootDisk.newDisk.map { URL(fileURLWithPath: $0.path) }
                ?? DiskSettings.fileURL(
                    id: bootDisk.diskID,
                    format: "qcow2",
                    directory: DiskSettings.defaultDirectory,
                )
            provision = try await acceptProvision(
                vmID: vmID,
                params: params,
                diskID: bootDisk.diskID,
                destPath: destPath,
                cloudImagePath: bootDisk.cloudImagePath ?? "",
                generation: vm.specGeneration,
                backgroundTasks: backgroundTasks,
                db: db,
            )
        }

        do {
            try await insertVMAndDisk(vm: vm, disk: bootDisk.newDisk, cloudInitPath: cloudInitPath, db: db)
        } catch {
            // No row means nothing to resume: close the record so it cannot strand a later start.
            if let provision {
                await provision.abandon(reason: error.localizedDescription)
            }
            throw error
        }

        if let provision {
            let taskID = await submitProvisioningTask(
                provision: provision, backgroundTasks: backgroundTasks,
            )
            return .provisioning(taskID: taskID, vm: vm)
        }

        return .created(vm)
    }

    // MARK: - Update VM

    public static func updateVM(
        id: String,
        params: UpdateVMParams,
        db: DatabasePool,
        hostGPUDevices: [HostGPUDevice]? = nil,
    ) async throws -> VM {
        let usbDevices = try persistableUSBDevices(params.usbDevices)
        let gpuDevices = try persistableGPUDevices(params.gpuDevices, hostDevices: hostGPUDevices)
        let normalized = UpdateVMParams(
            name: params.name,
            cpuCount: params.cpuCount,
            memoryMB: params.memoryMB,
            networkId: params.networkId,
            portForwards: params.portForwards,
            usbDevices: usbDevices,
            gpuDevices: gpuDevices,
            description: params.description,
            bootOrder: params.bootOrder,
            displayResolution: params.displayResolution,
            additionalDiskIds: params.additionalDiskIds,
            sharedPaths: params.sharedPaths,
            uefi: params.uefi,
            tpmEnabled: params.tpmEnabled,
            startOnBoot: params.startOnBoot,
        )
        try validateUpdateVMInputs(params: normalized)

        let encodedFields = encodeUpdateFields(params: normalized)

        return try await db.write { db -> VM in
            guard var vm = try VM.fetchOne(db, key: id) else {
                throw BarkVisorError.notFound()
            }

            try validateUpdateReferences(params: normalized, vm: vm, db: db)
            try assertUSBUnclaimed(normalized.usbDevices, excludingVMId: id, db: db)
            try assertGPUUnclaimed(
                normalized.gpuDevices, excludingVMId: id, db: db,
                hostDevices: hostGPUDevices ?? [],
            )

            let isRunning = vm.state != "stopped" && vm.state != "error"
            let hardwareChanged = detectHardwareChanges(
                params: normalized, encoded: encodedFields, vm: vm,
            )
            let specTouched = hardwareChanged
                || params.name != nil
                || params.description != nil

            applyUpdates(params: normalized, encoded: encodedFields, to: &vm)

            if isRunning, hardwareChanged { vm.pendingChanges = true }
            vm.updatedAt = iso8601.string(from: Date())
            vm.syncSpecProjection(bumpGeneration: specTouched)

            try vm.update(db)
            return vm
        }
    }

    /// Replace VM columns from a WorkloadSpec (PAS-35). Refreshes stored `specJson`.
    public static func updateVMSpec(
        id: String,
        spec: WorkloadSpec,
        db: DatabasePool,
        hostDevices: [HostUSBDevice]? = nil,
        expectedGeneration: Int? = nil,
    ) async throws -> VM {
        // Shape-only pre-check. The bind-aware uniqueness check runs inside
        // `WorkloadSpecProjector.apply` below, which is the first place the
        // stored `portForwards` are in scope — an omitted `host` has to be
        // judged as the bind it inherits, not as a wildcard.
        try WorkloadSpecProjector.validate(
            spec, existingID: id, checkPortForwardUniqueness: false,
        )
        var normalized = spec
        if !normalized.spec.usb.isEmpty {
            let usbDevices = try persistableUSBDevices(
                normalized.spec.usb.map { USBPassthroughService.passthrough(from: $0) },
                hostDevices: hostDevices,
            ) ?? []
            normalized.spec.usb = usbDevices.map { USBPassthroughService.workload(from: $0) }
        }
        if !normalized.spec.gpu.isEmpty {
            let gpuDevices = try persistableGPUDevices(
                normalized.spec.gpu.map { GPUPassthroughService.passthrough(from: $0) },
            ) ?? []
            normalized.spec.gpu = gpuDevices.map { GPUPassthroughService.workload(from: $0) }
        }
        let spec = normalized
        return try await db.write { db in
            guard var vm = try VM.fetchOne(db, key: id) else {
                throw BarkVisorError.notFound()
            }
            if let expectedGeneration, vm.specGeneration != expectedGeneration {
                throw BarkVisorError.conflict(
                    "configuration generation \(vm.specGeneration) is newer than \(expectedGeneration)",
                )
            }
            var spec = spec
            if vm.isApplication {
                var body = spec.spec
                body.env = AppTemplate.mergeEnv(
                    existing: WorkloadSpecJSON.decode(vm.specJson)?.spec.env,
                    incoming: body.env,
                    disk: ComposeRuntime.readEnv(id: vm.id),
                )
                spec.spec = body
            }
            let isRunning = vm.state != "stopped" && vm.state != "error"
            let before = vm
            try WorkloadSpecProjector.apply(spec, to: &vm)
            if !vm.isApplication {
                try validateAppliedVMSpec(spec: spec, vm: vm, db: db)
            } else {
                try PortRegistry.assertAvailable(
                    vm.decodedPortForwards, excludingVM: vm.id, db: db,
                )
            }
            try assertUSBUnclaimed(vm.decodedUSBDevices, excludingVMId: id, db: db)
            try assertGPUUnclaimed(vm.decodedGPUDevices, excludingVMId: id, db: db)
            if isRunning, detectHardwareChanges(before: before, after: vm) {
                vm.pendingChanges = true
            }
            vm.updatedAt = iso8601.string(from: Date())
            vm.syncSpecProjection(bumpGeneration: true)
            try vm.update(db)
            return vm
        }
    }

    // MARK: - Delete VM

    /// Deletes a workload through a durable `vm.delete` operation (BV-06).
    ///
    /// The record is accepted *before* the row is marked `deleting`, so a daemon death at any
    /// point leaves a record the next startup can resume. A repeat with the same
    /// `X-BarkVisor-Operation-Id` replays that record instead of conflicting; a fresh key
    /// against a row with an open delete returns `409` naming the in-flight operation.
    ///
    /// The returned `taskID` is the durable record's id, not a per-process handle. That is the
    /// id `TaskController` falls back to `WorkloadOperationStore` with, so a client holding it
    /// still gets status and progress after a restart drops the in-memory task. The in-memory
    /// task is submitted under the same id, so live status and SSE keep working too.
    public static func deleteVM(
        id: String,
        keepDisk: Bool,
        vmManager: VMManager,
        backgroundTasks: BackgroundTaskManager,
        db: DatabasePool,
        dataDir: URL,
        operationID: String? = nil,
    ) async throws -> (taskID: String, vmName: String, operationID: String) {
        // Admission — accept, decide replay-versus-drive, and submit — is serialized per
        // workload. A replay can otherwise arrive in the window after the first request
        // accepted the record but before it submitted its worker: the live-task check would
        // see nothing, take a replacement attempt, and then lose the `submit` race to a
        // duplicate task ID, leaving the stale worker holding a superseded attempt and the
        // row stranded in `deleting` with no worker at all.
        try await deleteAdmissionGate.withLock(id) {
            try await admitDelete(
                id: id,
                keepDisk: keepDisk,
                vmManager: vmManager,
                backgroundTasks: backgroundTasks,
                db: db,
                dataDir: dataDir,
                suppliedOperationID: operationID,
            )
        }
    }

    private static let deleteAdmissionGate = KeyedAsyncGate()

    private static func admitDelete(
        id: String,
        keepDisk: Bool,
        vmManager: VMManager,
        backgroundTasks: BackgroundTaskManager,
        db: DatabasePool,
        dataDir: URL,
        suppliedOperationID: String?,
    ) async throws -> (taskID: String, vmName: String, operationID: String) {
        let deleteOperationID = WorkloadOperationCoordinator.makeOperationID(
            supplied: suppliedOperationID, action: "delete", workloadID: id,
        )
        let acceptance = try await WorkloadOperationStore.accept(
            db: db,
            idempotencyKey: deleteOperationID,
            workloadID: id,
            kind: WorkloadOperationKind.vmDelete,
            requestedGeneration: specGeneration(id: id, db: db),
            inputPayload: WorkloadDeleteIntent.encode(
                WorkloadDeleteIntent(
                    keepDisk: keepDisk,
                    vmName: vmName(id: id, db: db) ?? id,
                ),
            ),
        )
        let record = acceptance.record
        let taskID = record.id

        // A finished delete replays its stored result. Never reopen it: the record is
        // completed, and a workload that has since reused the id must not be deleted again.
        if record.status == WorkloadOperationStatus.completed {
            return (
                taskID: taskID,
                vmName: record.deleteIntent?.vmName ?? id,
                operationID: deleteOperationID,
            )
        }
        // A replay must not steal the attempt from a worker that is still running it: the
        // live task would then fail its next `setPhase` and abandon the row in `deleting`.
        // Only an open record with no live worker (a crash left it orphaned) needs a new
        // attempt, so that this request can drive the cleanup.
        if !acceptance.started {
            let live = await backgroundTasks.status(taskID)
            if live?.status == .running || live?.status == .queued {
                return (
                    taskID: taskID,
                    vmName: record.deleteIntent?.vmName ?? id,
                    operationID: deleteOperationID,
                )
            }
        }

        let attempt = acceptance.started
            ? record
            : try await WorkloadOperationStore.beginReplacement(db: db, operationID: record.id)

        guard let vm = try await db.read({ db in try VM.fetchOne(db, key: id) }) else {
            // No row: the delete already finished. Complete the record so a replayed key
            // resolves to that result rather than a 404 or a second side effect.
            _ = try await WorkloadOperationStore.complete(
                db: db,
                operationID: attempt.id,
                attemptID: attempt.attemptID,
                phase: VMDelete.phaseRowDeleted,
                recoveryOutcome: VMDelete.outcomeDeleted,
                resultPayload: id,
            )
            return (
                taskID: taskID,
                vmName: attempt.deleteIntent?.vmName ?? id,
                operationID: deleteOperationID,
            )
        }

        // A durable `vm.provision` record owns a `provisioning` row, so a delete is not racing
        // an unowned background task: the record will be failed and the row released below.
        var hasResumableProvision = false
        if vm.state == "provisioning" {
            hasResumableProvision = try await WorkloadOperationStore.openOperation(
                db: db, workloadID: id, kind: WorkloadOperationKind.vmProvision,
            ) != nil
        }
        guard canDelete(
            vm, hasResumableDelete: true, hasResumableProvision: hasResumableProvision,
        ) else {
            try await refuseDelete(record: attempt, db: db, state: vm.state)
            throw BarkVisorError.conflict(
                vm.isApplication
                    ? "App must be stopped before deleting"
                    : "VM must be stopped before deleting",
            )
        }
        guard await !vmManager.isActiveOrStarting(id) else {
            try await refuseDelete(record: attempt, db: db, message: "Workload \(id) is starting or running")
            throw BarkVisorError.conflict("VM is currently starting or running")
        }

        try await markVMAsDeleting(
            id: id, db: db, hasResumableProvision: hasResumableProvision,
        )
        if vm.isApplication {
            await backgroundTasks.cancel(ApplicationLifecycleService.taskID(forCreate: id))
        }
        if hasResumableProvision {
            // Cancelling does not stop a clone already inside `qemu-img convert` — that call is a
            // synchronous subprocess, so the write outlives the cancel. Closing the record is what
            // actually revokes the claim: `VMProvision` re-checks it after the clone and removes the
            // destination it produced, and its finalisation writes nothing. So the delete can
            // remove the disk now without racing the clone into an orphan file or a stale `stopped`.
            await backgroundTasks.cancel(provisionTaskID(vmID: id))
            await failOpenProvision(id: id, db: db)
        }
        await submitDeleteTask(
            id: id,
            taskID: taskID,
            attemptID: attempt.attemptID,
            deleteOperationID: deleteOperationID,
            vmManager: vmManager,
            backgroundTasks: backgroundTasks,
            db: db,
            dataDir: dataDir,
        )

        return (taskID: taskID, vmName: vm.name, operationID: deleteOperationID)
    }

    /// Closes an open `vm.provision` record so the next startup does not resume a clone for a
    /// workload that is being deleted. The row is the only thing the clone writes, so dropping
    /// the record is enough: the delete removes the partial destination with the disk.
    private static func failOpenProvision(id: String, db: DatabasePool) async {
        guard let open = try? await WorkloadOperationStore.openOperation(
            db: db, workloadID: id, kind: WorkloadOperationKind.vmProvision,
        ) else { return }
        _ = try? await WorkloadOperationStore.fail(
            db: db,
            operationID: open.id,
            attemptID: open.attemptID,
            phase: open.phase,
            recoveryOutcome: VMProvision.outcomeIncomplete,
            error: "Workload was deleted while its disk was being cloned",
        )
    }

    private static func specGeneration(id: String, db: DatabasePool) async throws -> Int {
        try await db.read { db in try VM.fetchOne(db, key: id)?.specGeneration ?? 0 }
    }

    private static func vmName(id: String, db: DatabasePool) async throws -> String? {
        try await db.read { db in try VM.fetchOne(db, key: id)?.name }
    }

    private static func refuseDelete(
        record: WorkloadOperationRecord,
        db: DatabasePool,
        state: String? = nil,
        message: String? = nil,
    ) async throws {
        let reason = message ?? "Workload \(record.workloadID) cannot be deleted from state \(state ?? "unknown")"
        _ = try? await WorkloadOperationStore.fail(
            db: db,
            operationID: record.id,
            attemptID: record.attemptID,
            phase: record.phase,
            recoveryOutcome: VMDelete.outcomeRefused,
            error: reason,
        )
    }

    private static func submitDeleteTask(
        id: String,
        taskID: String,
        attemptID: String,
        deleteOperationID: String,
        vmManager: VMManager,
        backgroundTasks: BackgroundTaskManager,
        db: DatabasePool,
        dataDir: URL,
    ) async {
        await backgroundTasks.submit(taskID, kind: .vmDelete) { @Sendable in
            do {
                try await vmManager.operations.perform(
                    workloadID: id,
                    operationID: deleteOperationID,
                    kind: .delete,
                    load: { try await WorkloadOperationCoordinator.observation(id: id, db: db) },
                ) { _ in
                    try await VMDelete.run(
                        operationID: taskID,
                        attemptID: attemptID,
                        vmManager: vmManager,
                        backgroundTasks: backgroundTasks,
                        taskID: taskID,
                        db: db,
                        dataDir: dataDir,
                    )
                }
                return nil
            } catch {
                // An interrupted delete leaves the row `deleting` and the record open so the
                // next startup resumes it; only a real failure resets the row to `error`.
                if !VMDelete.isInterruption(error) {
                    await handleDeleteFailure(vmID: id, db: db, error: error)
                }
                throw error
            }
        }
    }
}

// MARK: - Create VM Helpers

extension VMLifecycleService {
    fileprivate struct BootDiskResult {
        let diskID: String
        let newDisk: Disk?
        let isCloudImageMode: Bool
        let cloudImagePath: String?
    }

    fileprivate static func resolveBootDisk(
        params: CreateVMParams,
        vmID: String,
        vmName: String,
        now: String,
        db: DatabasePool,
    ) async throws -> BootDiskResult {
        if let existingId = params.existingDiskId {
            let diskID = try await db.write { db in
                if try VM.fetchOne(db, key: vmID) != nil {
                    throw BarkVisorError.conflict("Workload \(vmID) already exists")
                }
                guard let disk = try Disk.fetchOne(db, key: existingId) else {
                    throw BarkVisorError.badRequest("Disk not found")
                }
                let attachments = try DiskService.attachmentsByDiskId(vms: VM.fetchAll(db), disks: [disk])
                guard attachments[disk.id] == nil else {
                    throw BarkVisorError.badRequest("Disk is already attached to another VM")
                }
                try db.execute(
                    sql: "UPDATE disks SET vmId = ? WHERE id = ?", arguments: [vmID, existingId],
                )
                return existingId
            }
            return BootDiskResult(
                diskID: diskID, newDisk: nil, isCloudImageMode: false, cloudImagePath: nil,
            )
        }

        if params.cloudImageId != nil {
            return try await resolveCloudImageDisk(
                params: params, vmID: vmID, vmName: vmName, now: now, db: db,
            )
        }

        return try await resolveISOModeDisk(
            params: params, vmID: vmID, vmName: vmName, now: now, db: db,
        )
    }

    fileprivate static func resolveCloudImageDisk(
        params: CreateVMParams,
        vmID: String,
        vmName: String,
        now: String,
        db: DatabasePool,
    ) async throws -> BootDiskResult {
        guard let cloudImageId = params.cloudImageId else {
            throw BarkVisorError.internalError("cloudImageId unexpectedly nil")
        }
        let cloudImage = try await db.read { db in
            try VMImage.fetchOne(db, key: cloudImageId)
        }
        guard let cloudImage, cloudImage.imageType == "cloud-image", cloudImage.status == "ready",
              let imagePath = cloudImage.path
        else {
            throw BarkVisorError.badRequest("Cloud image not found or not ready")
        }
        if let profile = GuestProfiles.profile(for: params.vmType) {
            let imageArchNorm = PlatformCapabilities.normalizedArch(cloudImage.arch)
            guard imageArchNorm == profile.arch else {
                throw BarkVisorError.badRequest(
                    "Image arch (\(cloudImage.arch)) does not match VM type (\(params.vmType))",
                )
            }
        }

        let id = UUID().uuidString
        let disksDir = try await db.read { try DiskSettings.resolvedDirectory(from: $0) }
        let diskPath = DiskSettings.fileURL(id: id, format: "qcow2", directory: disksDir)
        let estimatedSize = Int64(params.diskSizeGB ?? 20) * 1_024 * 1_024 * 1_024

        let disk = Disk(
            id: id, name: "\(vmName)-disk",
            path: diskPath.path, sizeBytes: estimatedSize,
            format: "qcow2", vmId: vmID, autoCreated: false,
            status: "creating", createdAt: now,
        )
        return BootDiskResult(
            diskID: id, newDisk: disk, isCloudImageMode: true, cloudImagePath: imagePath,
        )
    }

    fileprivate static func resolveISOModeDisk(
        params: CreateVMParams,
        vmID: String,
        vmName: String,
        now: String,
        db: DatabasePool,
    ) async throws -> BootDiskResult {
        guard let diskSizeGB = params.diskSizeGB, diskSizeGB >= 1 else {
            throw BarkVisorError.badRequest("diskSizeGB required for ISO mode and must be >= 1")
        }

        if let isoId = params.isoId {
            let iso = try await db.read { db in
                try VMImage.fetchOne(db, key: isoId)
            }
            guard let iso, iso.imageType == "iso", iso.status == "ready" else {
                throw BarkVisorError.badRequest("ISO image not found or not ready")
            }
            if let profile = GuestProfiles.profile(for: params.vmType) {
                let imageArchNorm = PlatformCapabilities.normalizedArch(iso.arch)
                guard imageArchNorm == profile.arch else {
                    throw BarkVisorError.badRequest(
                        "ISO arch (\(iso.arch)) does not match VM type (\(params.vmType))",
                    )
                }
            }
        }

        let id = UUID().uuidString
        let disksDir = try await db.read { try DiskSettings.resolvedDirectory(from: $0) }
        let diskPath = DiskSettings.fileURL(id: id, format: "qcow2", directory: disksDir)
        try DiskService.createBlank(path: diskPath, sizeGB: diskSizeGB)
        let diskSize = Int64(diskSizeGB) * 1_024 * 1_024 * 1_024

        let disk = Disk(
            id: id, name: "\(vmName)-disk",
            path: diskPath.path, sizeBytes: diskSize,
            format: "qcow2", vmId: vmID, autoCreated: false,
            status: "ready", createdAt: now,
        )
        return BootDiskResult(diskID: id, newDisk: disk, isCloudImageMode: false, cloudImagePath: nil)
    }

    fileprivate static func resolveCloudInitPath(
        params: CreateVMParams,
        vmID: String,
        isCloudImageMode: Bool,
        macAddress: String?,
    ) throws -> String? {
        guard !isCloudImageMode else { return nil }
        let ciKeys = params.cloudInit?.sshAuthorizedKeys?.filter { !$0.isEmpty } ?? []
        let ciUserData = params.cloudInit?.userData?.trimmingCharacters(in: .whitespacesAndNewlines)
        let needsSeedISO = !ciKeys.isEmpty || !(ciUserData ?? "").isEmpty
        guard needsSeedISO else { return nil }
        let isoURL = try CloudInitService.generateISO(
            vmID: vmID, vmName: params.name,
            sshKeys: ciKeys,
            userData: ciUserData,
            instanceID: vmID,
            macAddress: macAddress,
        )
        return isoURL.path
    }

    fileprivate static func resolveISOIds(
        params: CreateVMParams,
        db: DatabasePool,
    ) async throws -> String? {
        var isoIdList: [String] = []
        if let isoId = params.isoId { isoIdList.append(isoId) }
        if params.vmType.hasPrefix("windows") {
            let virtioWinUrl =
                "https://fedorapeople.org/groups/virt/virtio-win/direct-downloads/stable-virtio/virtio-win.iso"
            let virtioImage = try await db.read { db in
                try VMImage
                    .filter(Column("sourceUrl") == virtioWinUrl)
                    .filter(Column("status") == "ready")
                    .fetchOne(db)
            }
            if let virtioImage, !isoIdList.contains(virtioImage.id) {
                isoIdList.append(virtioImage.id)
            }
        }
        return isoIdList.isEmpty ? nil : JSONColumnCoding.encode(isoIdList)
    }

    // swiftlint:disable:next function_parameter_count
    fileprivate static func buildVM(
        id: String,
        params: CreateVMParams,
        now: String,
        bootDisk: BootDiskResult,
        cloudInitPath: String?,
        isoIdsJSON: String?,
        macAddress: String? = nil,
    ) -> VM {
        var vm = VM(
            id: id, name: params.name, vmType: params.vmType,
            state: bootDisk.isCloudImageMode ? "provisioning" : "stopped",
            cpuCount: params.cpuCount, memoryMb: params.memoryMB,
            bootDiskId: bootDisk.diskID, isoIds: isoIdsJSON,
            networkId: params.networkId,
            cloudInitPath: cloudInitPath,
            description: params.description, bootOrder: params.bootOrder,
            displayResolution: params.displayResolution, additionalDiskIds: nil,
            uefi: params.uefi ?? true,
            tpmEnabled: params.tpmEnabled ?? params.vmType.hasPrefix("windows"),
            macAddress: macAddress ?? MACAddress.generateQemu(),
            sharedPaths: JSONColumnCoding.encode(params.sharedPaths),
            portForwards: JSONColumnCoding.encode(params.portForwards),
            usbDevices: JSONColumnCoding.encode(
                (try? persistableUSBDevices(params.usbDevices)) ?? params.usbDevices,
            ),
            gpuDevices: JSONColumnCoding.encode(
                (try? persistableGPUDevices(params.gpuDevices)) ?? params.gpuDevices,
            ),
            autoCreated: false,
            pendingChanges: false,
            createdAt: now, updatedAt: now,
        )
        vm.setOverrides(params.overrides)
        vm.setHealth(params.health)
        vm.syncSpecProjection(bumpGeneration: false)
        return vm
    }

    fileprivate static func insertVMAndDisk(
        vm: VM,
        disk: Disk?,
        cloudInitPath: String?,
        db: DatabasePool,
    ) async throws {
        do {
            try await db.write { db in
                // Re-check the network here, not just in `validateCreateVMInputs`:
                // that pre-flight read has already released the pool, so a
                // concurrent `NetworkService.update` could have withdrawn
                // `hostfwd` since (#634).
                try assertNetworkSupportsPortForwards(
                    networkId: vm.networkId, forwardCount: vm.decodedPortForwards.count, db: db,
                )
                try assertUSBUnclaimed(vm.decodedUSBDevices, excludingVMId: vm.id, db: db)
                try assertGPUUnclaimed(vm.decodedGPUDevices, excludingVMId: vm.id, db: db)
                if let d = disk {
                    try d.insert(db)
                }
                try vm.insert(db)
            }
        } catch {
            Log.vm.error("VM creation failed during DB insert: \(error)")
            if let disk, !DiskSettings.isHostDevicePath(disk.path) {
                try? FileManager.default.removeItem(atPath: disk.path)
            }
            if let ciPath = cloudInitPath {
                try? FileManager.default.removeItem(atPath: ciPath)
            }
            throw error
        }
    }

    // swiftlint:disable:next function_parameter_count
    fileprivate static func acceptProvision(
        vmID: String,
        params: CreateVMParams,
        diskID: String,
        destPath: URL,
        cloudImagePath: String,
        generation: Int,
        backgroundTasks: BackgroundTaskManager,
        db: DatabasePool,
    ) async throws -> AcceptedProvision? {
        let intent = WorkloadProvisionIntent(
            sourceImagePath: cloudImagePath,
            destinationPath: destPath.path,
            diskID: diskID,
            sizeGB: params.diskSizeGB,
            vmName: params.name,
            sshAuthorizedKeys: params.cloudInit?.sshAuthorizedKeys?.filter { !$0.isEmpty } ?? [],
            userData: params.cloudInit?.userData?.trimmingCharacters(in: .whitespacesAndNewlines),
        )
        let acceptance = try await WorkloadOperationStore.accept(
            db: db,
            idempotencyKey: nil,
            workloadID: vmID,
            kind: WorkloadOperationKind.vmProvision,
            requestedGeneration: generation,
            inputPayload: WorkloadProvisionIntent.encode(intent),
        )
        let taskID = provisionTaskID(vmID: vmID)
        guard acceptance.started else {
            // A replay must not steal the attempt from a worker still running the clone: that
            // worker's next checkpoint would fail and abandon the row in `provisioning`. Only an
            // open record with no live worker (a crash left it orphaned) needs a new attempt.
            if let live = await backgroundTasks.status(taskID),
               live.status == .running || live.status == .queued {
                return nil
            }
            let attempt = try await WorkloadOperationStore.beginReplacement(
                db: db, operationID: acceptance.record.id,
            )
            return AcceptedProvision(record: attempt, taskID: taskID, db: db)
        }
        return AcceptedProvision(record: acceptance.record, taskID: taskID, db: db)
    }

    fileprivate static func provisionTaskID(vmID: String) -> String {
        "disk-clone:\(vmID)"
    }

    fileprivate static func submitProvisioningTask(
        provision: AcceptedProvision,
        backgroundTasks: BackgroundTaskManager,
    ) async -> String {
        await backgroundTasks.submit(provision.taskID, kind: .vmProvision) { @Sendable in
            // A clone failure is recorded by `VMProvision` itself: it removes the partial
            // destination, resets the disk row, and moves the workload to `error` so start and
            // delete both work again. The task only re-throws so the in-memory task reports it.
            try await VMProvision.run(
                operationID: provision.record.id,
                attemptID: provision.record.attemptID,
                backgroundTasks: backgroundTasks,
                taskID: provision.taskID,
                db: provision.db,
            )
            return nil
        }
        return provision.taskID
    }

    fileprivate static func completePlaceholderIfNeeded(
        params: CreateVMParams,
        vmID: String,
        now: String,
        db: DatabasePool,
        backgroundTasks: BackgroundTaskManager,
    ) async throws -> CreateVMResult? {
        let placeholder = try await db.read { db -> (VM, Disk)? in
            guard try PendingDeploy.filter(PendingDeploy.Columns.vmId == vmID).fetchOne(db) != nil
            else {
                return nil
            }
            guard let vm = try VM.fetchOne(db, key: vmID) else { return nil }
            guard let bootDiskId = vm.bootDiskId,
                  let disk = try Disk.fetchOne(db, key: bootDiskId)
            else { return nil }
            return (vm, disk)
        }
        guard let (existing, disk) = placeholder else { return nil }

        // The placeholder is already whole: a durable `vm.provision` finished the clone before
        // the daemon died, and the resume marker only outlived it. Re-running the lifecycle would
        // push the row back into `provisioning` and clone the same image a second time.
        if disk.status == "ready", existing.state != "provisioning" {
            await TemplateDeployService.settlePending(vmID: vmID, failure: nil, db: db)
            return .created(existing)
        }

        let bootDisk: BootDiskResult
        if params.cloudImageId != nil {
            let resolved = try await resolveCloudImageDisk(
                params: params, vmID: vmID, vmName: params.name, now: now, db: db,
            )
            bootDisk = BootDiskResult(
                diskID: disk.id,
                newDisk: nil,
                isCloudImageMode: true,
                cloudImagePath: resolved.cloudImagePath,
            )
        } else {
            if let isoId = params.isoId {
                let iso = try await db.read { db in
                    try VMImage.fetchOne(db, key: isoId)
                }
                guard let iso, iso.imageType == "iso", iso.status == "ready" else {
                    throw BarkVisorError.badRequest("ISO image not found or not ready")
                }
                if let profile = GuestProfiles.profile(for: params.vmType) {
                    let imageArchNorm = PlatformCapabilities.normalizedArch(iso.arch)
                    guard imageArchNorm == profile.arch else {
                        throw BarkVisorError.badRequest(
                            "ISO arch (\(iso.arch)) does not match VM type (\(params.vmType))",
                        )
                    }
                }
            }
            if let sizeGB = params.diskSizeGB, sizeGB >= 1,
               !FileManager.default.fileExists(atPath: disk.path) {
                try DiskService.createBlank(
                    path: URL(fileURLWithPath: disk.path), sizeGB: sizeGB,
                )
            }
            try await db.write { db in
                try db.execute(
                    sql: "UPDATE disks SET status = 'ready' WHERE id = ?",
                    arguments: [disk.id],
                )
            }
            bootDisk = BootDiskResult(
                diskID: disk.id,
                newDisk: nil,
                isCloudImageMode: false,
                cloudImagePath: nil,
            )
        }

        let cloudInitPath = try resolveCloudInitPath(
            params: params, vmID: vmID, isCloudImageMode: bootDisk.isCloudImageMode,
            macAddress: existing.macAddress,
        )
        let isoIdsJSON = try await resolveISOIds(params: params, db: db)
        var vm = buildVM(
            id: vmID, params: params, now: now,
            bootDisk: bootDisk, cloudInitPath: cloudInitPath,
            isoIdsJSON: isoIdsJSON,
            macAddress: existing.macAddress,
        )
        vm.name = existing.name
        vm.macAddress = existing.macAddress
        vm.createdAt = existing.createdAt
        vm.bootDiskId = disk.id
        vm.syncSpecProjection(bumpGeneration: true)
        let row = vm

        let provision: AcceptedProvision? = if bootDisk.isCloudImageMode {
            // Accepted before the row is rewritten, so the clone window always has a record.
            try await acceptProvision(
                vmID: vmID,
                params: params,
                diskID: disk.id,
                destPath: URL(fileURLWithPath: disk.path),
                cloudImagePath: bootDisk.cloudImagePath ?? "",
                generation: row.specGeneration,
                backgroundTasks: backgroundTasks,
                db: db,
            )
        } else {
            nil
        }

        try await db.write { db in
            // The rebuild restores the deploy's original port forwards from
            // `params`, not from the placeholder row, which a concurrent
            // `updateVM` may have cleared. That clears the forwards the
            // network-update guard reads, so the network may have been switched
            // to isolated in the meantime. Validate the row about to be written
            // here, in the transaction that writes it (#634).
            try assertNetworkSupportsPortForwards(
                networkId: row.networkId, forwardCount: row.decodedPortForwards.count, db: db,
            )
            try row.update(db)
        }

        if let provision {
            let taskID = await submitProvisioningTask(
                provision: provision, backgroundTasks: backgroundTasks,
            )
            return .provisioning(taskID: taskID, vm: row)
        }
        if bootDisk.isCloudImageMode {
            // A live worker already owns this clone; the row is still `provisioning` under it.
            return .provisioning(taskID: provisionTaskID(vmID: vmID), vm: row)
        }
        return .created(row)
    }
}

/// A `vm.provision` record a create request owns, together with the in-memory task that drives
/// it. `record` is the attempt this request may write; a newer attempt supersedes it.
struct AcceptedProvision {
    let record: WorkloadOperationRecord
    let taskID: String
    let db: DatabasePool

    /// Closes a record whose workload row never landed, so a later start has nothing to resume.
    func abandon(reason: String) async {
        _ = try? await WorkloadOperationStore.fail(
            db: db,
            operationID: record.id,
            attemptID: record.attemptID,
            phase: record.phase,
            recoveryOutcome: VMProvision.outcomeWorkloadMissing,
            error: reason,
        )
    }
}

// MARK: - Update VM Helpers

extension VMLifecycleService {
    /// Network existence, spec/record mode, and port occupancy after a spec is projected.
    /// Shared by `updateVMSpec` and PAS-80 dry-run apply.
    static func validateAppliedVMSpec(spec: WorkloadSpec, vm: VM, db: Database) throws {
        let appliedNetwork: Network? =
            if let netId = vm.networkId {
                try Network.fetchOne(db, key: netId)
            } else {
                nil
            }
        if vm.networkId != nil, appliedNetwork == nil {
            throw BarkVisorError.notFound("Network not found")
        }
        if let specNet = spec.spec.networks.first {
            try NetworkCapability.requireSpecNetwork(specNet, record: appliedNetwork)
        } else {
            try NetworkCapability.requirePortForwardsAllowed(
                count: vm.decodedPortForwards.count,
                network: appliedNetwork,
            )
        }
        try PortRegistry.assertAvailable(
            vm.decodedPortForwards, excludingVM: vm.id, db: db,
        )
        try assertUSBUnclaimed(vm.decodedUSBDevices, excludingVMId: vm.id, db: db)
        try assertGPUUnclaimed(vm.decodedGPUDevices, excludingVMId: vm.id, db: db)
    }

    fileprivate static func validateUpdateVMInputs(params: UpdateVMParams) throws {
        if let name = params.name { try validateVMName(name) }
        if let cpu = params.cpuCount {
            try validateCPUCount(cpu)
        }
        if let mem = params.memoryMB {
            try validateMemoryMB(mem)
        }
        if let usb = params.usbDevices, !usb.isEmpty {
            try PlatformCapabilities.requireUSBPassthrough()
        }
        if let gpu = params.gpuDevices, !gpu.isEmpty {
            try PlatformCapabilities.requireVFIOPassthrough()
        }
    }

    static func maxAssignableCPUs() -> Int {
        maxAssignableHostCPUs(PlatformHost.cpuCount)
    }

    static func maxAssignableMemoryMB() -> Int {
        max(128, PlatformHost.physicalMemoryMB - 4_096)
    }

    /// vCPUs must be at least 1 and leave two logical CPUs for the host.
    static func validateCPUCount(_ cpuCount: Int) throws {
        let maxCPUs = maxAssignableCPUs()
        let hostCPUs = PlatformHost.cpuCount
        let reserved = hostCPUReserve(hostCPUs)
        guard cpuCount >= 1, cpuCount <= maxCPUs else {
            throw BarkVisorError.badRequest(
                "cpuCount must be between 1 and \(maxCPUs) (host has \(hostCPUs) logical CPU\(hostCPUs == 1 ? "" : "s"); \(reserved) reserved for the Device)",
            )
        }
    }

    static func validateMemoryMB(_ memoryMB: Int) throws {
        let maxMemoryMB = maxAssignableMemoryMB()
        let hostMemoryMB = PlatformHost.physicalMemoryMB
        guard memoryMB >= 128, memoryMB <= maxMemoryMB else {
            throw BarkVisorError.badRequest(
                "memoryMB must be between 128 and \(maxMemoryMB) (host has \(hostMemoryMB) MB physical memory; 4096 MB reserved for the Device)",
            )
        }
    }

    /// Network existence and mode/forwards compatibility for a VM row that is
    /// about to be persisted.
    ///
    /// **Must** be called inside the write transaction that inserts or updates
    /// the row (#634). The pre-flight in `validateCreateVMInputs` reads the
    /// network in its own transaction, so without this the create seam could
    /// validate NAT, lose the write lock to a `NetworkService.update` that
    /// flips the mode to isolated, and then insert a forwarding VM against a
    /// network that can no longer launch it — while a running QEMU still held
    /// the port socket `PortRegistry.claims` had just stopped counting.
    static func assertNetworkSupportsPortForwards(
        networkId: String?,
        forwardCount: Int,
        db: Database,
    ) throws {
        guard let networkId else { return } // implicit NAT always publishes hostfwd
        guard let network = try Network.fetchOne(db, key: networkId) else {
            throw BarkVisorError.notFound("Network not found")
        }
        try NetworkCapability.requirePortForwardsAllowed(count: forwardCount, network: network)
    }

    fileprivate static func validateUpdateReferences(
        params: UpdateVMParams,
        vm: VM,
        db: Database,
    ) throws {
        let forwardCount =
            params.portForwards?.count ?? vm.decodedPortForwards.count
        try assertNetworkSupportsPortForwards(
            networkId: params.networkId ?? vm.networkId, forwardCount: forwardCount, db: db,
        )
        let rules = params.portForwards ?? vm.decodedPortForwards
        try PortRegistry.assertAvailable(rules, excludingVM: vm.id, db: db)
        if let diskIds = params.additionalDiskIds, !diskIds.isEmpty {
            let existingDisks = try Disk.filter(keys: diskIds).fetchAll(db)
            let existingIds = Set(existingDisks.map(\.id))
            let missing = diskIds.filter { !existingIds.contains($0) }
            if !missing.isEmpty {
                throw BarkVisorError.badRequest("Disk(s) not found: \(missing.joined(separator: ", "))")
            }
            try requireAttachableDisks(existingDisks.map(\.id), to: vm, db: db)
        }
    }

    /// Refuses a disk that another Workload boots from or has attached.
    ///
    /// Only a newly added disk is checked: an earlier release may have saved a
    /// shared one, and that must not block every other edit of this Workload.
    static func requireAttachableDisks(_ diskIds: [String], to vm: VM, db: Database) throws {
        let kept = Set(vm.decodedAdditionalDiskIds)
        let added = try Disk.filter(keys: diskIds.filter { !kept.contains($0) }).fetchAll(db)
        guard !added.isEmpty else { return }
        let attachments = try DiskService.attachmentsByDiskId(vms: VM.fetchAll(db), disks: added)
        for disk in added {
            if let other = attachments[disk.id]?.first(where: { $0.vmId != vm.id }) {
                throw BarkVisorError.conflict("Disk \(disk.name) is already attached to \(other.vmName)")
            }
        }
    }
}
