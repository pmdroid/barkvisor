Feature: Packages install one BarkVisor service
  Scenario: one service replaces an earlier daemon and server pair
    When the appliance unit suite runs
    Then the appliance unit suite passes
