import SwiftUI

/// The novel module uses the app palette and one set of navigation, surface and row rules (DesignKit).
enum NovelStyle {
    static var title: Font { .stv(17, weight: .semibold) }
    static var metadata: Font { .stv(12) }
}

struct NovelBookRow: View {
    let title: String
    let author: String
    let kind: String
    let cover: String?
    var latest = ""
    var subtitle = ""
    var rank: Int? = nil
    var body: some View {
        HStack(alignment: .top, spacing: DS.Space.s14) {
            WebCover(url: cover, title: title).dsPosterFrame(DS.Poster.Book.thumb)
            VStack(alignment: .leading, spacing: 7) {
                Text(rank.map { "\($0). \(title)" } ?? title).font(NovelStyle.title).foregroundStyle(STVTheme.text).lineLimit(2)
                Text([author, kind].filter { !$0.isEmpty }.joined(separator: " · "))
                    .font(NovelStyle.metadata).foregroundStyle(STVTheme.secondary).lineLimit(2)
                if !latest.isEmpty { Text(latest).font(.stv(11)).foregroundStyle(STVTheme.secondary).lineLimit(1) }
                if !subtitle.isEmpty { Text(subtitle).font(.stv(11)).foregroundStyle(STVTheme.accent).lineLimit(1) }
            }.frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
