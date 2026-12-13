#if DEBUG
  /// A broken coverage rule a test switches on (`SyncMachine.coverageMutant`): every claim the rules forbid keeps a
  /// mutant that must make a test fail (decision 0005, section 2). Debug builds only; nothing sets one outside tests.
  enum CoverageMutant: Hashable, Sendable, CaseIterable {
    /// A withdrawal records its range instead of cutting it.
    case withdrawAdds
  }
#endif
