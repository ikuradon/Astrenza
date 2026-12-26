/// What the network allows the resolvers without a tap.
public struct ResolveNetwork: Hashable, Sendable {
  /// Mobile data mode (R7): notes are asked of the open sessions only.
  public var mobileData: Bool
  /// Pictures come from the cache only until a tap, and link pages are not read. Mobile data mode alone does not say
  /// so: through the user's preview server both load there too (`PictureLoading`).
  public var picturesWait: Bool

  public init(mobileData: Bool, picturesWait: Bool) {
    self.mobileData = mobileData
    self.picturesWait = picturesWait
  }

  /// Without a preview server the two are one.
  public init(mobileData: Bool) { self.init(mobileData: mobileData, picturesWait: mobileData) }
}
