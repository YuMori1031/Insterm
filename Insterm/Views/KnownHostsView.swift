//
//  KnownHostsView.swift
//  Insterm
//
//  Created by Yusuke Mori on 2026/12/07.
//

import SwiftUI
import UIKit

struct KnownHostsView: View {
    var profiles: [HostProfileModel]
    @State private var searchText = ""
    @State private var hosts: [KnownHostModel]
    @State private var pendingRevocation: KnownHostModel?

    init(hosts: [KnownHostModel] = KnownHostModel.entries(), profiles: [HostProfileModel] = []) {
        self.profiles = profiles
        #if DEBUG && targetEnvironment(simulator)
        // 画面遷移テストでは、実際の信頼記録を書き換えずに一覧の詳細画面を開けるようにする。
        if ProcessInfo.processInfo.arguments.contains("-seed-known-host-for-navigation-test") {
            _hosts = State(initialValue: [KnownHostModel(hostname: "navigation.example", port: 22, fingerprint: "SHA256:UITest")])
            return
        }
        #endif
        _hosts = State(initialValue: hosts)
    }

    // 表示と検索で同じ登録名を使う。信頼記録との照合にはアドレスとポートの両方が必要。
    private func registeredName(for host: KnownHostModel) -> String? {
        profiles.first {
            $0.hostname.caseInsensitiveCompare(host.hostname) == .orderedSame && $0.port == host.port
        }?.name
    }

    private var filteredHosts: [KnownHostModel] {
        hosts.matchingSearch(searchText) { host, query in
            host.hostname.localizedStandardContains(query)
                || String(host.port).contains(query)
                || registeredName(for: host)?.localizedStandardContains(query) == true
        }
    }

    var body: some View {
        List(filteredHosts) { host in
            NavigationLink(value: host) {
                Label {
                    VStack(alignment: .leading, spacing: 3) {
                        if let name = registeredName(for: host), !name.isEmpty, name != host.hostname {
                            Text(verbatim: name)
                            Text(verbatim: host.hostname).font(.subheadline).foregroundStyle(.secondary)
                        } else {
                            Text(verbatim: host.hostname)
                        }
                        Text("Port: \(host.port, format: .number.grouping(.never))")
                            .foregroundStyle(.secondary)
                            .font(.subheadline)
                    }
                    .frame(minHeight: 44)
                } icon: {
                    HostKeyFingerprintIcon()
                        .frame(width: 22, height: 22)
                        .foregroundStyle(.tint)
                }
            }
            .contextMenu {
                Button("Delete", systemImage: "trash", role: .destructive) {
                    pendingRevocation = host
                }
            }
            .swipeActions(allowsFullSwipe: false) {
                // スワイプでは確認だけを開き、行を通常のアニメーションで元の位置に戻す。
                Button("Delete", systemImage: "trash") { pendingRevocation = host }
                    .tint(.red)
            }
        }
        .modifier(NavigationListTopSpacing())
        .overlay {
            if hosts.isEmpty {
                ContentUnavailableView {
                    Label {
                        Text("No Known Hosts")
                    } icon: {
                        HostKeyFingerprintIcon()
                            .frame(width: 42, height: 42)
                    }
                }
            } else if filteredHosts.isEmpty {
                ContentUnavailableView.search(text: searchText)
            }
        }
        .searchable(text: $searchText, placement: .navigationBarDrawer(displayMode: .always), prompt: Text("Search"))
        .navigationDestination(for: KnownHostModel.self) { KnownHostDetailView(host: $0) }
        .navigationTitle("Known Hosts")
        .navigationBarTitleDisplayMode(.inline)
        .confirmationDialog("Delete This Host Key Record?", isPresented: Binding(
            get: { pendingRevocation != nil },
            set: { if !$0 { pendingRevocation = nil } }
        ), titleVisibility: .visible, presenting: pendingRevocation) { host in
            Button("Delete", role: .destructive) {
                host.revoke()
                hosts = KnownHostModel.entries()
            }
        } message: { _ in
            Text("You’ll be asked to verify the host key the next time you connect.")
        }
    }
}

// SSHホスト鍵の指紋を表すInsterm独自の絵柄。ホーム・一覧・空表示で同じ図形を使う。
struct HostKeyFingerprintIcon: View {
    var body: some View {
        FingerprintRidges()
            .stroke(.foreground, style: StrokeStyle(lineWidth: 1.45, lineCap: .round, lineJoin: .round))
            .accessibilityHidden(true)
    }

    private struct FingerprintRidges: Shape {
        func path(in rect: CGRect) -> Path {
            let size = min(rect.width, rect.height)
            var ridges = Path()
            ridges.move(to: CGPoint(x: 4, y: 6))
            ridges.addQuadCurve(to: CGPoint(x: 16, y: 6), control: CGPoint(x: 10, y: -1))
            ridges.move(to: CGPoint(x: 2.6, y: 10))
            ridges.addCurve(to: CGPoint(x: 17.4, y: 10),
                            control1: CGPoint(x: 2.6, y: 3.5), control2: CGPoint(x: 17.4, y: 3.5))
            ridges.addQuadCurve(to: CGPoint(x: 16.8, y: 15.8), control: CGPoint(x: 18.2, y: 13.2))
            ridges.move(to: CGPoint(x: 4.3, y: 15.2))
            ridges.addQuadCurve(to: CGPoint(x: 5.4, y: 10.6), control: CGPoint(x: 5.4, y: 13.4))
            ridges.addCurve(to: CGPoint(x: 14.6, y: 10.6),
                            control1: CGPoint(x: 5.4, y: 6.6), control2: CGPoint(x: 14.6, y: 6.6))
            ridges.addQuadCurve(to: CGPoint(x: 13.5, y: 17.9), control: CGPoint(x: 15.7, y: 14.7))
            ridges.move(to: CGPoint(x: 7, y: 17.4))
            ridges.addQuadCurve(to: CGPoint(x: 8.3, y: 11.2), control: CGPoint(x: 8.5, y: 15.3))
            ridges.addCurve(to: CGPoint(x: 11.8, y: 11.2),
                            control1: CGPoint(x: 8.3, y: 9.4), control2: CGPoint(x: 11.8, y: 9.4))
            ridges.addQuadCurve(to: CGPoint(x: 10.2, y: 19), control: CGPoint(x: 12.5, y: 15.8))
            return ridges.applying(CGAffineTransform(
                a: size / 20, b: 0, c: 0, d: size / 20, tx: rect.midX - size / 2, ty: rect.midY - size / 2
            ))
        }
    }
}

private struct KnownHostDetailView: View {
    let host: KnownHostModel

    var body: some View {
        Form {
            Section {
                LabeledContent("Host", value: host.hostname)
                LabeledContent("Port", value: host.port.formatted(.number.grouping(.never)))
            }
            Section("Host Key Fingerprint") {
                Text(verbatim: host.fingerprint)
                    .font(.body.monospaced())
                    .textSelection(.enabled)
                Button("Copy Fingerprint", systemImage: "document.on.document") {
                    UIPasteboard.general.string = host.fingerprint
                }
            }
        }
        .navigationTitle("Host Key")
        .navigationBarTitleDisplayMode(.inline)
    }
}

#Preview("信頼済みホスト") {
    NavigationStack {
        KnownHostsView(hosts: [
            KnownHostModel(hostname: "lab.example", port: 22, fingerprint: "SHA256:ExampleFingerprint")
        ])
    }
}

#Preview("ホスト鍵の情報") {
    NavigationStack {
        KnownHostDetailView(host: KnownHostModel(
            hostname: "lab.example", port: 22, fingerprint: "SHA256:ExampleFingerprint"
        ))
    }
}
