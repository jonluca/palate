import SwiftUI

struct JournalVisitRow: View {
  let visit: JournalVisit
  // Intl used the default language's date and hour conventions independently of system clock overrides.
  static let displayLocale = Locale(
    identifier: Locale.preferredLanguages.first ?? Locale.current.identifier)

  static func time(_ date: Date, in zone: TimeZone?) -> String {
    date.formatted(
      Date.FormatStyle(
        date: .omitted, time: .shortened, locale: displayLocale, timeZone: zone ?? .current))
  }

  static func day(_ date: Date, in zone: TimeZone?) -> String {
    date.formatted(
      Date.FormatStyle(
        date: .abbreviated, time: .omitted, locale: displayLocale, timeZone: zone ?? .current))
  }

  private var dateLabel: String {
    let day = Self.day(visit.start, in: visit.timeZone)
    return visit.allDay ? day : "\(day) at \(Self.time(visit.start, in: visit.timeZone))"
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack(alignment: .top, spacing: 8) {
        VStack(alignment: .leading, spacing: 4) {
          Text(visit.name ?? visit.suggestion ?? "Unknown Location").font(.headline).lineLimit(1)
          Text(dateLabel).font(.footnote).foregroundStyle(PalateStyle.muted)
        }
        Spacer(minLength: 0)
        HStack(spacing: 4) {
          Circle().fill(visit.status.color).frame(width: 8, height: 8)
          Text(visit.status.rawValue.uppercased()).font(.caption2.weight(.medium)).foregroundStyle(
            visit.status.color)
        }
      }
      HStack {
        ViewThatFits(in: .horizontal) {
          HStack(spacing: 9) { badges }
          VStack(alignment: .leading, spacing: 4) { badges }
        }
        Spacer(minLength: 2)
        Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(PalateStyle.muted)
      }
    }.padding(16).frame(maxWidth: .infinity, alignment: .leading).contentShape(.rect)
  }

  @ViewBuilder private var badges: some View {
    Label("\(visit.photoCount.formatted()) photos", systemImage: "photo").font(.footnote)
      .foregroundStyle(PalateStyle.muted)
    if visit.food {
      Text("🍽️ Food").font(.caption2).foregroundStyle(.orange).padding(.horizontal, 7).padding(
        .vertical, 3
      )
      .background(.orange.opacity(0.1), in: .capsule)
    }
    if let title = visit.eventTitle, !title.isEmpty {
      Label((visit.allDay ? "📅 " : "") + title, systemImage: "calendar").lineLimit(1)
        .font(.caption2).foregroundStyle(PalateStyle.blue).padding(.horizontal, 7).padding(
          .vertical, 3
        )
        .background(PalateStyle.blue.opacity(0.12), in: .capsule)
    }
  }
}
