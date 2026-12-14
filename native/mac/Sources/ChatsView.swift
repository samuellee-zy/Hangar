import SwiftUI

struct ChatsView: View {
  @ObservedObject var lab: Lab
  @ObservedObject var profile: Profile
  @Environment(\.dismiss) private var dismiss
  @ViewState private var account = ""
  private var connections: [BrowserConnection] {
    profile.state.connections.filter {
      ["slack", "whatsapp", "messenger", "gmail"].contains($0.catalogId)
    }
  }
  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      HStack {
        Text("Chats").font(WorkspaceStyle.titleFont)
        Picker("Connection", selection: $account) {
          Text("Choose a connection").tag("")
          ForEach(connections, id: \.id) { c in Text(c.name + " · " + c.accountLabel).tag(c.id) }
        }.labelsHidden()
        Spacer()
        Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
      }.padding(12).background(WorkspaceStyle.panel).workspaceRule()
      if let c = connections.first(where: { $0.id == account }) {
        ChatAccount(
          lab: lab, connection: c,
          openProvider: {
            dismiss()
            lab.openService(c.id)
          }
        ).id(c.id)
      } else {
        ContentUnavailableView(connections.isEmpty ? "No chat connections" : "Choose a connection",
          systemImage: "bubble.left", description: Text(connections.isEmpty
            ? "Add Gmail, Slack, WhatsApp or Messenger in Settings → Connections."
            : "Use the Connection menu to choose which account to open."))
      }
    }
    .frame(
      minWidth: 360, idealWidth: 820, maxWidth: .infinity, minHeight: 380, idealHeight: 560,
      maxHeight: .infinity, alignment: .topLeading
    )
    .workspaceSheet()
    .onAppear {
      account =
        connections.first(where: { $0.id == profile.selected?.id })?.id
        ?? (connections.count == 1 ? connections[0].id : "")
    }
  }
}
private struct ChatAccount: View {
  @ObservedObject var lab: Lab
  let connection: BrowserConnection
  let openProvider: () -> Void
  @ViewState private var store: ChatStore?
  @ViewState private var peers = [ChatPeer]()
  @ViewState private var threads = [ChatThread]()
  @ViewState private var lastThread: String?
  @ViewState private var selection: ChatThread?
  @ViewState private var composing = false
  @ViewState private var recipients = Set<String>()
  @ViewState private var drafts = [String]()
  @ViewState private var problem = ""
  @ViewState private var busy = false
  @ViewState private var attempt = 0
  @ViewState private var query = ""
  @ViewState private var hits: [String]?
  @ViewState private var searchTask: Task<Void, Never>?
  @ViewState private var signIn = false
  @ViewState private var canSearch = false
  private var draftKey: String {
    selection?.id ?? "new/" + recipients.sorted().joined(separator: ",")
  }
  private func load() async {
    busy = true
    problem = ""
    defer { busy = false }
    do {
      let db = try lab.connector.messageStore(connection, root: lab.profile.directory)
      store = db
      canSearch = try Vault.get(lab.connector.key(connection))?.capabilities.contains("search.query") == true
      drafts = try db.draftDestinations()
      if ["slack", "whatsapp"].contains(connection.catalogId) {
        if let bytes = try db.directory(nowMs: epochMs),
          let saved = try? JSONDecoder().decode(ChatDirectory.self, from: bytes)
        {
          threads = saved.threads
          peers = saved.peers
        }
        if try Vault.get(lab.connector.key(connection))?.capabilities.contains("contacts.list")
          == true
        {
          peers = try await lab.connector.peers(connection)
        }
        threads = try await lab.connector.threads(connection, peers: peers)
        try db.saveDirectory(
          snapshot: JSONEncoder().encode(ChatDirectory(threads: threads, peers: peers)),
          nowMs: epochMs)
      }
    } catch {
      if (error as? ConnectorProbe.ProviderFailure)?.denied == true {
        canSearch = false
        threads = []
        peers = []
        selection = nil
        composing = false
      }
      if !Task.isCancelled { problem = error.localizedDescription }
    }
  }
  private func search() {
    guard canSearch && !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
    searchTask?.cancel()
    searchTask = Task {
      do {
        let found = try await lab.connector.search(connection, query: query)
        try Task.checkCancellation()
        hits = found
      } catch {
        if (error as? ConnectorProbe.ProviderFailure)?.denied == true { canSearch = false }
        if !Task.isCancelled { problem = error.localizedDescription }
      }
    }
  }
  private func select(_ thread: ChatThread?) {
    selection = thread
    if let thread { lastThread = thread.id }
    composing = thread == nil
    if thread == nil { recipients.removeAll() }
    drafts = (try? store?.draftDestinations()) ?? []
  }
  private var sidebar: some View {
    VStack(alignment: .leading) {
      if ["slack", "whatsapp"].contains(connection.catalogId) {
        Button("New conversation") { select(nil) }.disabled(store == nil)
      }
      TextField("Search " + connection.name, text: $query).workspaceSearchField()
        .padding(6).workspaceRule().onSubmit(search).disabled(!canSearch || busy)
      if let hits {
        Button("Back to conversations") { self.hits = nil }
        List(Array(hits.enumerated()), id: \.offset) { Text($0.element).textSelection(.enabled) }
      } else {
        ScrollViewReader { proxy in
          List {
            ForEach(
              drafts.filter {
                !$0.hasPrefix("group-name/")
                  && ($0.hasPrefix("new/") || !threads.map(\.id).contains($0))
              }, id: \.self
            ) { id in
              Button {
                if id.hasPrefix("new/") {
                  select(nil)
                  recipients = Set(id.dropFirst(4).split(separator: ",").map(String.init))
                } else {
                  select(
                    ChatThread(id: id, label: id, group: id.hasPrefix("G") || id.hasSuffix("@g.us"))
                  )
                }
              } label: {
                Label(
                  "Draft · " + id.replacingOccurrences(of: "new/", with: ""), systemImage: "pencil")
              }
            }
            ForEach(threads) { thread in
              Button {
                select(thread)
              } label: {
                VStack(alignment: .leading) {
                  Label(thread.label, systemImage: thread.group ? "person.2" : "person")
                  Text(thread.id + (drafts.contains(thread.id) ? " · Draft" : "")).font(.caption)
                    .foregroundStyle(.secondary)
                }.selectionTick((selection?.id ?? lastThread) == thread.id)
              }.buttonStyle(.plain).id(thread.id).accessibilityAddTraits(
                (selection?.id ?? lastThread) == thread.id ? .isSelected : [])
            }
          }.onAppear { if let lastThread { proxy.scrollTo(lastThread, anchor: .center) } }
        }
      }
    }.padding(8)
  }
  @ViewBuilder private func detail(_ narrow: Bool) -> some View {
    if narrow {
      Button("Back to conversations") {
        selection = nil
        composing = false
      }.buttonStyle(.borderless).padding(.horizontal)
    }
    if composing {
      DisclosureGroup("Recipients (\(recipients.count))") {
        ScrollView {
          ForEach(peers) { peer in
            Toggle(
              peer.name + " · " + peer.id,
              isOn: Binding(
                get: { recipients.contains(peer.id) },
                set: { on in
                  if on { recipients.insert(peer.id) } else { recipients.remove(peer.id) }
                })
            ).toggleStyle(.checkbox)
          }
        }.frame(maxHeight: 145)
      }.padding(.horizontal)
    }
    if let store, selection != nil || composing && !recipients.isEmpty {
      ChatTimeline(
        connector: lab.connector, connection: connection, thread: selection, peers: peers,
        recipients: recipients.sorted(), draftKey: draftKey, store: store
      ) { new in
        threads.removeAll { $0.id == new.id }
        threads.insert(new, at: 0)
        select(new)
      }.id(draftKey)
    } else {
      Spacer()
    }
  }
  var body: some View {
    VStack(alignment: .leading) {
      if ["slack", "gmail", "whatsapp"].contains(connection.catalogId) {
        if !problem.isEmpty && store != nil { Text(problem).padding(.horizontal) }
        HStack {
          Button("Message access…") { signIn = true }
          Button("Open in " + connection.name, action: openProvider)
          Button("Refresh") { attempt += 1 }.disabled(store == nil || busy)
          if busy { ProgressView().controlSize(.small) }
        }.buttonStyle(.borderless).padding(.horizontal, 12).padding(.vertical, 6)
        if store == nil && !busy {
          ContentUnavailableView {
            Label("Connect " + connection.paneLabel, systemImage: "bubble.left.and.bubble.right")
          } description: {
            Text("Choose Message access to " + (connection.catalogId == "whatsapp"
              ? "link your phone." : "authorize this account.") + " You can also open the website directly.")
            if !problem.isEmpty && !problem.hasPrefix("Connect message access") { Text(problem) }
          }.frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
        GeometryReader { geometry in
          HStack(spacing: 0) {
            if geometry.size.width >= 620 || selection == nil && !composing {
              sidebar.frame(
                maxWidth: geometry.size.width >= 620
                  && ["slack", "whatsapp"].contains(connection.catalogId)
                  ? 245 : .infinity)
            }
            if geometry.size.width >= 620 || selection != nil || composing {
              if ["slack", "whatsapp"].contains(connection.catalogId) {
                Divider()
                VStack(alignment: .leading, spacing: 8) { detail(geometry.size.width < 620) }
              }
            }
          }
        }
        }
      } else {
        ContentUnavailableView {
          Label("Conversations in " + connection.name, systemImage: "bubble.left.and.bubble.right")
        } description: {
          Text("Read history, start a group or send a message in the signed-in provider pane.")
        } actions: {
          Button("Open " + connection.name, action: openProvider)
        }
      }
    }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading).task(id: attempt) {
      if ["slack", "gmail", "whatsapp"].contains(connection.catalogId) { await load() }
    }
    .sheet(
      isPresented: $signIn,
      onDismiss: {
        lab.connector.cancel()
        attempt += 1
      }
    ) { ConnectorView(probe: lab.connector, connection: connection) }
    .onDisappear { searchTask?.cancel() }
  }
}
private struct ChatTimeline: View {
  let connector: ConnectorProbe
  let connection: BrowserConnection
  let thread: ChatThread?
  let peers: [ChatPeer]
  let recipients: [String]
  let draftKey: String
  let store: ChatStore
  let sent: (ChatThread) -> Void
  @ViewState private var messages = [ChatMessage]()
  @ViewState private var pending = [PendingSend]()
  @ViewState private var bodyText = ""
  @ViewState private var next: String?
  @ViewState private var boundary = ""
  @ViewState private var error = ""
  @ViewState private var sending = false
  @ViewState private var loading = false
  @ViewState private var bottom = true
  @ViewState private var readWrite = false
  @ViewState private var groupName = ""
  @ViewState private var expires = [String: Int64]()
  @ViewState private var members = [String]()
  @ViewState private var loadedOlder = false
  @ViewState private var review: PendingSend?
  private func refreshPending() { pending = (try? store.pending(draftId: draftKey)) ?? [] }
  private func load(older: Bool) async {
    guard let thread, !loading else { return }
    loading = true
    defer { loading = false }
    do {
      let batch = try await connector.history(
        connection, thread: thread, cursor: older ? next : nil, store: store,
        known: messages.map(\.remoteId))
      try Task.checkCancellation()
      for id in batch.deleted { expires.removeValue(forKey: id) }
      expires.merge(batch.expirations) { _, new in new }
      let all = messages.filter { !batch.deleted.contains($0.remoteId) } + batch.messages
      messages = Dictionary(all.map { ($0.remoteId, $0) }, uniquingKeysWith: { _, b in b }).values
        .sorted { ($0.timestampMs, $0.remoteId) < ($1.timestampMs, $1.remoteId) }
      if older { loadedOlder = true }
      if older || !loadedOlder {
        next = batch.next
        boundary =
          batch.limited
          ? "Earlier messages are outside Slack’s available retention."
          : batch.next == nil ? "Beginning of available Slack history" : ""
      }
      if let coverage = batch.coverage { boundary = coverage }
      refreshPending()
      bodyText = try store.draft(destination: draftKey)
      error = ""
    } catch {
      if !Task.isCancelled {
        if (error as? ConnectorProbe.ProviderFailure)?.denied == true {
          messages = []
          next = nil
          boundary = "Message access needs attention."
        } else {
          boundary = "Showing previously loaded messages. Offline history covers up to 30 days."
        }
        self.error = error.localizedDescription
      }
    }
  }
  var body: some View {
    VStack(alignment: .leading) {
      Text(
        thread?.label
          ?? recipients.compactMap { id in peers.first(where: { $0.id == id })?.name ?? id }.joined(
            separator: ", ")
      ).font(.headline)
      if thread == nil && recipients.count > 1 && connection.catalogId == "whatsapp" {
        TextField("WhatsApp group name", text: $groupName).onChange(of: groupName) { _, name in
          do { try store.saveDraft(destination: "group-name/" + draftKey, body: name) } catch {
            self.error = error.localizedDescription
          }
        }
      }
      if let thread {
        Text(connection.name + " · " + connection.accountLabel + " · " + thread.id).font(.caption)
        if !members.isEmpty {
          Text(
            members.map { id in
              peers.first(where: { $0.id == id }).map { $0.name + " · " + id } ?? id
            }.joined(separator: ", ")
          ).font(.caption).textSelection(.enabled)
        }
        ScrollViewReader { reader in
          ScrollView {
            LazyVStack(alignment: .leading, spacing: 10) {
              if next != nil {
                Button(
                  next?.hasPrefix("phone:") == true
                    ? "Request earlier messages from phone" : "Load older messages"
                ) {
                  let first = messages.first?.remoteId
                  Task {
                    await load(older: true)
                    if let first { reader.scrollTo(first, anchor: .top) }
                  }
                }.disabled(loading)
              }
              if !boundary.isEmpty { Text(boundary).font(.caption).foregroundStyle(.secondary) }
              ForEach(messages, id: \.remoteId) { message in
                VStack(alignment: .leading) {
                  Text(
                    (peers.first(where: { $0.id == message.sender })?.name ?? message.sender)
                      + " · "
                      + Date(timeIntervalSince1970: Double(message.timestampMs) / 1000).formatted()
                  ).font(.caption)
                  Text(message.body).textSelection(.enabled)
                }.id(message.remoteId)
              }
            }.frame(maxWidth: .infinity, alignment: .leading)
          }.defaultScrollAnchor(.bottom)
            .onScrollGeometryChange(for: Bool.self) {
              $0.contentSize.height - $0.visibleRect.maxY < 28
            } action: { _, value in
              bottom = value
            }
            .onChange(of: messages.last?.remoteId) { _, last in
              if bottom, let last { reader.scrollTo(last, anchor: .bottom) }
            }
        }
      } else {
        Spacer()
      }
      ForEach(pending, id: \.id) { item in
        HStack {
          Text(
            item.status == "uncertain" || item.status == "sending"
              ? "Delivery uncertain · Check this conversation before sending again."
              : item.status == "queued"
                ? "Saved in outbox · Awaiting dispatch" : "Send failed · Draft saved"
          ).font(.caption)
          if item.status == "uncertain" || item.status == "failed" {
            if let id = item.destination, thread?.id != id {
              Button("Check conversation") {
                sent(ChatThread(id: id, label: id, group: recipients.count > 1))
              }
            }
            Button("Review…") { review = item }
          }
        }
      }
      if !error.isEmpty { Text(error).font(.caption).foregroundStyle(.secondary) }
      TextField(
        "Message",
        text: Binding(
          get: { bodyText },
          set: { v in
            do {
              try store.saveDraft(destination: draftKey, body: v)
              bodyText = v
            } catch { self.error = error.localizedDescription }
          }), axis: .vertical
      ).lineLimit(1...5)
      HStack {
        if !readWrite { Text("Grant sending in Message access.").font(.caption) }
        Spacer()
        Button("Send") {
          let text = bodyText
          sending = true
          error = ""
          Task {
            defer {
              sending = false
              refreshPending()
            }
            do {
              let destination = try await connector.send(
                connection, thread: thread, recipients: recipients, draft: draftKey, body: text,
                store: store, groupName: groupName)
              bodyText = try store.draft(destination: draftKey)
              sent(destination)
              if thread != nil { await load(older: false) }
            } catch { self.error = error.localizedDescription }
          }
        }.disabled(
          !readWrite || sending || bodyText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || pending.contains(where: {
              ["uncertain", "sending"].contains($0.status) && $0.body == bodyText
            }))
      }
    }.padding().alert(
      "Remove this outbox entry?",
      isPresented: Binding(get: { review != nil }, set: { if !$0 { review = nil } }),
      presenting: review
    ) { entry in
      Button("Keep entry", role: .cancel) { review = nil }
      Button("Remove entry") {
        do {
          try store.dismissPending(id: entry.id, draftId: draftKey)
          refreshPending()
        } catch { self.error = error.localizedDescription }
        review = nil
      }
    } message: { entry in
      Text(
        entry.status == "uncertain"
          ? "Check the conversation first. Removing this entry keeps the draft and allows you to send its text again."
          : "The draft will remain available to edit and send.")
    }.task(id: expires.values.min()) {
      guard let first = expires.values.min() else { return }
      do {
        try await Task.sleep(for: .milliseconds(max(0, first - epochMs)))
        let now = epochMs
        let ended = Set(expires.compactMap { $0.value <= now ? $0.key : nil })
        messages.removeAll { ended.contains($0.remoteId) }
        expires = expires.filter { !ended.contains($0.key) }
      } catch {}
    }.task {
      do {
        groupName = try store.draft(destination: "group-name/" + draftKey)
        bodyText = try store.draft(destination: draftKey)
        let caps = try Vault.get(connector.key(connection))?.capabilities ?? []
        readWrite =
          caps.contains("messaging.send")
          && (thread != nil
            || caps.contains(recipients.count > 1 ? "messaging.openGroup" : "messaging.open"))
        refreshPending()
        if let thread {
          messages = try store.history(destination: thread.id, nowMs: epochMs)
          await load(older: false)
          if thread.group {
            members = (try? await connector.members(connection, thread: thread)) ?? []
          }
          while !Task.isCancelled {
            try await Task.sleep(for: .seconds(connection.catalogId == "whatsapp" ? 5 : 75))
            await load(older: false)
          }
        }
      } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
    }
  }
}
