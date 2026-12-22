import Foundation
import GRDB

// MARK: - Delete VM Helpers

extension VMLifecycleService {
    /// `hasResumableDelete` admits a row already marked `deleting` when a durable `vm.delete`
    /// record exists for it. That is the interrupted-delete case: the row is already claimed
    /// by an operation that will either resume or fail, so neither a replay nor a retry is a
    /// conflicting second delete. Without a record, `deleting` still means a delete is in
    /// flight under a key this caller does not own.
    ///
    /// `hasResumableProvision` is the same idea for `provisioning`: a durable `vm.provision`
    /// record owns that row and will either finish the clone or fail it, so the delete is not
    /// racing an unowned background task. A successful recovery leaves the row `stopped` and a
    /// failed one leaves it `error` — both already admitted above — so this only covers the
    /// window where the clone is still outstanding or its own row reset could not land.
    static func canDelete(
        _ vm: VM,
        hasResumableDelete: Bool = false,
        hasResumableProvision: Bool = false,
    ) -> Bool {
        switch vm.state {
        case "stopped", "error":
            return true
        case "provisioning":
            return vm.isApplication || hasResumableProvision
        case "starting":
            return vm.isApplication
        case "deleting":
            return hasResumableDelete
        default:
            return false
        }
    }

    static func markVMAsDeleting(
        id: String,
        db: DatabasePool,
        hasResumableProvision: Bool = false,
    ) async throws {
        let marked = try await db.write { db -> Bool in
            guard let current = try VM.fetchOne(db, key: id),
                  canDelete(
                      current,
                      hasResumableDelete: true,
                      hasResumableProvision: hasResumableProvision,
                  )
            else {
                return false
            }
            try db.execute(
                sql: "UPDATE vms SET state = 'deleting', updatedAt = ? WHERE id = ?",
                arguments: [iso8601.string(from: Date()), id],
            )
            return true
        }
        guard marked else {
            throw BarkVisorError.conflict("VM state changed concurrently — cannot delete")
        }
    }

    static func deleteVMResources(
        vm: VM,
        keepDisk: Bool,
        db: DatabasePool,
        dataDir: URL,
        holdingSlot: Bool = false,
        operationID: String? = nil,
    ) async throws {
        if vm.isApplication {
            try await ApplicationLifecycleService.down(
                vm: vm,
                db: db,
                dataDir: dataDir,
                operationID: operationID,
                holdingSlot: holdingSlot,
            )
        }
        try await removeDeleteDisks(vm: vm, keepDisk: keepDisk, db: db)
        try await releaseDeleteResources(vm: vm, db: db, dataDir: dataDir)
    }

    /// Detaches the boot disk (or deletes it) and releases the workload's additional disks.
    /// Idempotent: an already-detached or already-deleted disk is a no-op.
    static func removeDeleteDisks(
        vm: VM,
        keepDisk: Bool,
        db: DatabasePool,
    ) async throws {
        if let bootDiskId = vm.bootDiskId, !bootDiskId.isEmpty {
            try await deleteOrDetachBootDisk(
                bootDiskId: bootDiskId, vmID: vm.id, keepDisk: keepDisk, db: db,
            )
        }

        let additionalDiskIds = vm.decodedAdditionalDiskIds
        if !additionalDiskIds.isEmpty {
            _ = try await db.write { db in
                for diskId in additionalDiskIds {
                    try db.execute(
                        sql: "UPDATE disks SET vmId = NULL WHERE id = ? AND vmId = ?",
                        arguments: [diskId, vm.id],
                    )
                }
            }
        }
    }

    /// Releases the host resources a delete holds: VFIO bindings, per-VM state directories,
    /// and the auto-created network when this workload was its last user. Every step tolerates
    /// a partial previous run.
    static func releaseDeleteResources(
        vm: VM,
        db: DatabasePool,
        dataDir: URL,
    ) async throws {
        GPUPassthroughService.releaseVFIO(vm.decodedGPUDevices)

        if vm.cloudInitPath != nil {
            let ciDir = dataDir.appendingPathComponent("cloud-init/\(vm.id)")
            try? FileManager.default.removeItem(at: ciDir)
        }

        let fwDir = dataDir.appendingPathComponent("efivars/\(vm.id)")
        try? FileManager.default.removeItem(at: fwDir)

        let tpmDir = dataDir.appendingPathComponent("tpm/\(vm.id)")
        try? FileManager.default.removeItem(at: tpmDir)

        if let netId = vm.networkId {
            try await db.write { db in
                guard let network = try Network.fetchOne(db, key: netId), network.autoCreated else {
                    return
                }
                let otherVMs = try VM.filter(Column("networkId") == netId).filter(Column("id") != vm.id)
                    .fetchCount(db)
                if otherVMs == 0 {
                    _ = try Network.deleteOne(db, key: netId)
                }
            }
        }
    }

    private static func deleteOrDetachBootDisk(
        bootDiskId: String,
        vmID: String,
        keepDisk: Bool,
        db: DatabasePool,
    ) async throws {
        let sharedWith = try await db.read { db in
            try VM.filter(Column("id") != vmID).fetchAll(db).first { other in
                other.bootDiskId == bootDiskId || other.decodedAdditionalDiskIds.contains(bootDiskId)
            }?.name
        }
        if let sharedWith, !keepDisk {
            Log.vm.warning("Keeping disk \(bootDiskId): it is still attached to \(sharedWith)", vm: vmID)
        }
        if keepDisk || sharedWith != nil {
            try await db.write { db in
                try db.execute(
                    sql: "UPDATE disks SET vmId = NULL WHERE id = ? AND vmId = ?",
                    arguments: [bootDiskId, vmID],
                )
            }
            return
        }

        if let disk = try await db.read({ db in try Disk.fetchOne(db, key: bootDiskId) }) {
            let resolvedPath = (disk.path as NSString).resolvingSymlinksInPath
            if try await db.read({ try LibrarySettings.isManagedStoragePath(disk.path, db: $0) }) {
                try? FileManager.default.removeItem(atPath: resolvedPath)
            } else {
                Log.vm.warning(
                    "Refusing to delete disk outside data/Library directory: \(disk.path) -> \(resolvedPath)",
                    vm: vmID,
                )
            }
        }
        _ = try await db.write { db in
            try Disk.filter(Column("id") == bootDiskId).deleteAll(db)
        }
    }
}

// MARK: - Validation

extension VMLifecycleService {
    static func validateCreateVMInputs(
        params: CreateVMParams,
        db: DatabasePool,
    ) async throws {
        try validateVMName(params.name)
        if let id = params.id?.trimmingCharacters(in: .whitespacesAndNewlines), !id.isEmpty {
            try validateVMID(id)
            let taken = try await db.read { db -> Bool in
                guard try VM.fetchOne(db, key: id) != nil else { return false }
                let pending = try PendingDeploy
                    .filter(PendingDeploy.Columns.vmId == id)
                    .fetchOne(db)
                return pending == nil
            }
            if taken {
                throw BarkVisorError.conflict("Workload \(id) already exists")
            }
        }

        guard let profile = GuestProfiles.profile(for: params.vmType) else {
            let allowed = GuestProfiles.supportedIDs.joined(separator: "', '")
            throw BarkVisorError.badRequest("vmType must be '\(allowed)'")
        }
        // PAS-48: block cross-arch create/deploy (shared by TemplateDeployService).
        try PlatformCapabilities.requireCompatibleGuestArch(profile.arch)
        try validateCPUCount(params.cpuCount)
        try validateMemoryMB(params.memoryMB)

        let network: Network? =
            if let networkId = params.networkId {
                try await db.read { db in try Network.fetchOne(db, key: networkId) }
            } else {
                nil
            }
        if params.networkId != nil, network == nil {
            throw BarkVisorError.notFound("Network not found")
        }
        try NetworkCapability.requirePortForwardsAllowed(
            count: params.portForwards?.count ?? 0,
            network: network,
        )
        if let rules = params.portForwards {
            try await PortRegistry.assertAvailable(rules, db: db)
        }

        let hasISO = params.isoId != nil
        let hasCloudImage = params.cloudImageId != nil
        let hasExistingDisk = params.existingDiskId != nil

        guard hasISO || hasCloudImage || hasExistingDisk else {
            throw BarkVisorError.badRequest("Must provide isoId, cloudImageId, or existingDiskId")
        }
        guard !(hasISO && hasCloudImage) else {
            throw BarkVisorError.badRequest("Cannot provide both isoId and cloudImageId")
        }

        if let paths = params.sharedPaths {
            for path in paths {
                var isDir: ObjCBool = false
                guard FileManager.default.fileExists(atPath: path, isDirectory: &isDir), isDir.boolValue
                else {
                    throw BarkVisorError.badRequest(
                        "Shared path does not exist or is not a directory: \(path)",
                    )
                }
            }
        }

        if let ci = params.cloudInit {
            if let userData = ci.userData,
               !userData.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                try CloudInitService.validateUserData(
                    userData,
                    allowCatalogIdentityKeys: params.allowCatalogIdentityKeys,
                )
            }
        }

        if let usb = params.usbDevices, !usb.isEmpty {
            try PlatformCapabilities.requireUSBPassthrough()
            let normalized = try persistableUSBDevices(usb)
            try await db.read { db in
                try assertUSBUnclaimed(normalized ?? usb, db: db)
            }
        }

        if let gpu = params.gpuDevices, !gpu.isEmpty {
            try PlatformCapabilities.requireVFIOPassthrough()
            let normalized = try persistableGPUDevices(gpu)
            try await db.read { db in
                try assertGPUUnclaimed(normalized ?? gpu, db: db)
            }
        }
    }
}
