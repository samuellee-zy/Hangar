import SwiftUI

struct PushSettings: View {
  let lab: Lab
  @ObservedObject var manager: WebPushCoordinator
  @ViewState private var project = FirebaseProject()
  var body: some View {
    DisclosureGroup("Firebase project") {
      Text("In Firebase Console, open Project settings → General. Select your web app and copy these four values from its SDK configuration.")
        .font(.callout).fixedSize(horizontal: false, vertical: true)
      TextField("Project ID", text: $project.projectId)
      TextField("App ID", text: $project.appId)
      SecureField("API key", text: $project.apiKey)
      TextField("Messaging sender ID", text: $project.messagingSenderId)
      Button("Save project") {
        if let data = try? JSONEncoder().encode(project) {
          lab.edit(
            .setPreference(
              section: "notifications", key: "firebase",
              valueJson: String(decoding: data, as: UTF8.self)))
          manager.tick(lab)
        }
      }.disabled(!project.available)
      if !project.available {
        Text("Enter all four values without spaces. Use a lowercase project ID with letters, digits or hyphens.").font(.callout)
      } else if project != lab.profile.preference("notifications", "firebase", fallback: FirebaseProject()) {
        Text("Save the project to apply these changes.").font(.callout)
      } else if !manager.status.isEmpty {
        Text(manager.status).font(.callout).textSelection(.enabled)
      } else {
        Text("Project saved · " + String(manager.subscriptionCount) + " active push connections").font(.callout)
      }
      Text(
        "Enable notifications and Web Push above. Save drafts, reload each website and allow notifications when prompted."
      ).font(.caption)
    }.onAppear {
      project = lab.profile.preference("notifications", "firebase", fallback: FirebaseProject())
    }
  }
}
