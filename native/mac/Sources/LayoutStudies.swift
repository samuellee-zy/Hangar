import AppKit
// Native design studies use fictional content so the annotated layouts can travel with the source.
import SwiftUI

enum LayoutStudy: String, CaseIterable, Identifiable {
  case laptop = "Single-pane laptop"
  case four = "Four-pane workspace"
  case narrow = "Chats in a narrow window"
  var id: Self { self }
  var width: CGFloat { self == .narrow ? 560 : self == .four ? 1260 : 960 }
  var notes: [String] {
    switch self {
    case .laptop:
      [
        "The workspace switcher and folder stay at the leading edge. Each connection has an account label and a single activation target.",
        "The window toolbar opens workspace tools. The outlined pane owns keyboard focus. Its header holds page actions.",
        "Unread counts, sleep and audio states have text equivalents for VoiceOver. A muted player can continue playing.",
      ]
    case .four:
      [
        "Both Gmail panes show an account name. Moving focus changes the outline and first responder together.",
        "Drag a connection to a split edge. Drag a divider to resize. The header menu includes maximise, restore and pop-out.",
        "The compact rail keeps every service one click away. A pop-out has its own Keep on Top control.",
      ]
    case .narrow:
      [
        "Chats takes the reading area. The source and account stay visible beside each result.",
        "Escape or Back restores the previous pane and its keyboard focus. The workspace layout and proportions survive.",
        "The conversation list and timeline share wider windows. The inline composer keeps its draft when you switch accounts.",
      ]
    }
  }
}

struct ServiceIcon: View {
  let slug: String
  var size: CGFloat = 20
  private static let icons = NSCache<NSString, NSImage>()
  private var artwork: NSImage? {
    guard !slug.isEmpty else { return nil }
    if let image = Self.icons.object(forKey: slug as NSString) { return image }
    guard let url = Bundle.main.url(forResource: slug, withExtension: "svg", subdirectory: "icons"),
      let image = NSImage(contentsOf: url) else { return nil }
    Self.icons.setObject(image, forKey: slug as NSString)
    return image
  }
  var body: some View {
    if let image = artwork {
      Image(nsImage: image).renderingMode(["x", "github", "linear"].contains(slug) ? .template : .original)
        .resizable().scaledToFit().frame(width: size, height: size).foregroundStyle(.primary)
        .accessibilityHidden(true)
    } else {
      Image(systemName: "globe").resizable().scaledToFit().frame(width: size, height: size).accessibilityHidden(true)
    }
  }
}

private let studyRows = [
  ("gmail", "Gmail", "Studio", "12"), ("gmail", "Gmail", "Personal", "3"),
  ("google-calendar", "Calendar", "Studio", "Sleeping"), ("slack", "Slack", "Studio", "Playing"),
  ("facebook-messenger", "Messenger", "Personal", "Reconnecting"),
  ("whatsapp", "WhatsApp", "Personal", "Muted"),
]

struct LayoutStudyView: View {
  let study: LayoutStudy

  private var rail: some View {
    VStack(alignment: .leading, spacing: 17) {
      Label(study == .four ? "" : "Studio", systemImage: "rectangle.3.group")
        .font(.headline)
      if study != .four { Label("Daily services", systemImage: "folder").font(.caption) }
      ForEach(studyRows.indices, id: \.self) { index in
        let (icon, name, account, state) = studyRows[index]
        HStack(spacing: 10) {
          ServiceIcon(slug: icon)
          if study != .four {
            VStack(alignment: .leading) {
              Text(name).fontWeight(.medium)
              Text(account).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if Int(state) != nil {
              Text(state).font(.caption.monospacedDigit())
            } else {
              Image(
                systemName: ["moon", "speaker.wave.2", "arrow.clockwise", "speaker.slash"][
                  index - 2])
            }
          }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(name), \(account), \(state)")
      }
      Spacer()
    }
    .padding(16)
    .frame(width: study == .four ? 60 : 190)
    .background(.quaternary.opacity(0.5))
  }

  private func pane(_ index: Int, title: String, lines: [String], focused: Bool) -> some View {
    let (icon, name, account, _) = studyRows[index]
    return VStack(alignment: .leading, spacing: 0) {
      HStack {
        ServiceIcon(slug: icon)
        Text(name).fontWeight(.semibold)
        Text(account).foregroundStyle(.secondary)
        Spacer()
        Image(systemName: "arrow.clockwise")
        Image(systemName: "ellipsis.circle").padding(.leading, 7)
      }.padding(12)
      Divider()
      VStack(alignment: .leading, spacing: 11) {
        Text(title).font(.title2.bold()).padding(.bottom, 4)
        ForEach(lines, id: \.self) { line in
          Text(line).lineLimit(1)
          Divider()
        }
        Spacer(minLength: 0)
      }.padding(16)
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(Color(nsColor: .textBackgroundColor))
    .overlay {
      RoundedRectangle(cornerRadius: 9).strokeBorder(
        focused ? Color.accentColor : .secondary.opacity(0.4), lineWidth: focused ? 3 : 1)
    }
  }

  private var chats: some View {
    VStack(alignment: .leading, spacing: 12) {
      Label("Conversations", systemImage: "chevron.backward")
      Text("Chats").font(.largeTitle.bold())
      Text("Design review").font(.headline)
      Label("Slack · Studio", systemImage: "bubble.left.and.bubble.right").font(.caption)
      Text("Alex Kim, Robin Chen and you").font(.subheadline)
      Text("Group conversation").font(.caption).foregroundStyle(.secondary)
      Divider()
      Text("Alex Kim  ·  10:42").font(.caption)
      Text("The new calendar is ready for review. Can we walk through it this afternoon?")
      Spacer()
      HStack {
        Text("Message").foregroundStyle(.secondary)
        Spacer()
        Label("Send", systemImage: "arrow.up.circle")
      }
      .padding(8).background(.quaternary, in: RoundedRectangle(cornerRadius: 6))
    }.padding(22).frame(maxWidth: .infinity, alignment: .leading)
      .background(Color(nsColor: .textBackgroundColor))
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      Text(study.rawValue).font(.largeTitle.bold())
      HStack(spacing: 0) {
        if study != .narrow { rail }
        VStack(spacing: 5) {
          HStack {
            Text("Studio").font(.headline)
            Spacer()
            Label("Chats", systemImage: "bubble.left.and.bubble.right")
            Label("Return to call · Slack · Studio", systemImage: "phone.fill").padding(
              .leading, 10)
          }.padding(.horizontal, 16).frame(height: 40)
          if study == .narrow {
            chats
          } else if study == .laptop {
            pane(
              0, title: "Inbox",
              lines: [
                "Alex Kim   ·   Calendar review", "Studio updates   ·   This week",
                "Design team   ·   Friday notes",
              ], focused: true)
          } else {
            HStack(spacing: 6) {
              pane(0, title: "Inbox", lines: ["Design team   ·   Friday notes"], focused: true)
              pane(1, title: "Inbox", lines: ["Avery   ·   Weekend plans"], focused: false)
            }
            HStack(spacing: 6) {
              pane(
                3, title: "Design team", lines: ["Audio playing", "Alex   ·   Ready for review"],
                focused: false)
              pane(4, title: "Chats", lines: ["Reconnecting…"], focused: false)
            }
          }
        }.padding(6)
      }.frame(height: study == .four ? 492 : 410)
        .background(Color(nsColor: .windowBackgroundColor))
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(.secondary.opacity(0.4)) }
      ForEach(study.notes, id: \.self) { note in
        Text(note).font(.callout).fixedSize(horizontal: false, vertical: true)
      }
    }.padding(24).frame(width: study.width, alignment: .leading)
      .background(Color(nsColor: .controlBackgroundColor))
  }
}

@MainActor
func exportLayoutStudies(to directory: URL) throws {
  try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
  for (index, study) in LayoutStudy.allCases.enumerated() {
    let renderer = ImageRenderer(
      content: LayoutStudyView(study: study).environment(\.colorScheme, .light))
    var written = false
    renderer.render { size, draw in
      var bounds = CGRect(origin: .zero, size: size)
      let file = directory.appendingPathComponent(
        ["laptop", "four-pane", "narrow-chats"][index] + ".pdf")
      guard let context = CGContext(file as CFURL, mediaBox: &bounds, nil) else { return }
      context.beginPDFPage(nil)
      draw(context)
      context.endPDFPage()
      context.closePDF()
      written = true
    }
    if !written { throw CocoaError(.fileWriteUnknown) }
  }
}
