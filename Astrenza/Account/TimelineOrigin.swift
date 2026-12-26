import SyncCore

/// Whose posts a timeline shows.
enum TimelineOrigin: String, CaseIterable, Identifiable {
  case home
  case person
  case hashtag
  case list
  case filter

  var id: Self { self }

  init(_ subject: TimelineSubject?) {
    switch subject {
    case nil: self = .home
    case .home: self = .person
    case .hashtags: self = .hashtag
    case .list: self = .list
    case .filter: self = .filter
    }
  }

  var title: String {
    switch self {
    case .home: String(localized: "Home")
    case .person: String(localized: "Someone’s Home")
    case .hashtag: String(localized: "Hashtags")
    case .list: String(localized: "A list of people")
    case .filter: String(localized: "Relays or a filter")
    }
  }

  var symbol: String {
    switch self {
    case .home: "house"
    case .person: "person.crop.circle"
    case .hashtag: "number"
    case .list: "person.2"
    case .filter: "line.3.horizontal.decrease.circle"
    }
  }

  var explanation: String {
    switch self {
    case .home:
      String(
        localized: """
          The posts of Home for which all of this holds. Choose at least one thing below: without any, it is Home.
          """)
    case .person:
      String(
        localized: """
          What this person sees in Home: the posts of the people they follow. Of somebody who follows more than \
          \(TimelineSubject.followLimit) people, the \(TimelineSubject.followLimit) they followed last are read.
          """)
    case .hashtag:
      String(localized: "Everybody’s posts with one of these hashtags on the relays you read from.")
    case .list:
      String(localized: "The posts of the people on a list, one of yours or somebody else’s.")
    case .filter:
      String(
        localized: """
          Everybody’s posts on the relays named here, what fits a filter, or what a relay finds for your words. \
          Without a relay, those you read from are asked. Words then go to those the Search tab uses.
          """)
    }
  }
}
