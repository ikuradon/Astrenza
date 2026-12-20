/// Which end of an unloaded part a read loads: the end next to the stretch above it (`newer`), or the end next to the
/// stretch below it (`older`).
public enum HomeLoadEnd: Hashable, Sendable {
  case newer
  case older
}
