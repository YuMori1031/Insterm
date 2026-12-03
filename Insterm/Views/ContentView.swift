//
//  ContentView.swift
//  Insterm
//
//  Created by Yusuke Mori on 2023/11/01.
//

import SwiftUI

struct ContentView: View {
    let items: [ContentModel] = [
        ContentModel(title: String(localized: "SSH Setup"), iconName: "apple.terminal.fill", section: String(localized: "Remote Access")),
        ContentModel(title: String(localized: "About App"), iconName: "info.square.fill", section: String(localized: "Information")),
    ]
    
    private var sectionOrder: [String] {
        var sections = [String]()
        items.forEach { item in
            if !sections.contains(item.section) {
                sections.append(item.section)
            }
        }
        return sections
    }
    
    private var groupedItems: [String: [ContentModel]] {
        Dictionary(grouping: items, by: { $0.section })
    }
    
    var body: some View {
        NavigationStack {
            // ホームのタイトルと一覧を同じレイアウトに置き、広告表示後も間隔を一定にする。
            VStack(spacing: 0) {
                Text(verbatim: "Insterm")
                    .font(.headline)
                    .accessibilityAddTraits(.isHeader)
                    .padding(.vertical, 10)
                    .frame(maxWidth: .infinity, minHeight: 44)

                ViewThatFits(in: .vertical) {
                    menu.fixedSize(horizontal: false, vertical: true)
                    ScrollView { menu }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
            .background(Color(uiColor: .systemGroupedBackground))
            .toolbar(.hidden, for: .navigationBar)
        }
    }

    private var menu: some View {
        VStack(alignment: .leading, spacing: 20) {
            ForEach(sectionOrder, id: \.self) { section in
                VStack(alignment: .leading, spacing: 6) {
                    Text(section)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .accessibilityAddTraits(.isHeader)
                        .padding(.horizontal, 16)

                    VStack(spacing: 0) {
                        ForEach(groupedItems[section] ?? [], id: \.title) { item in
                            NavigationLink(destination: destinationView(for: item.title).toolbar(.visible, for: .navigationBar)) {
                                HStack {
                                    Label {
                                        Text(item.title)
                                    } icon: {
                                        Image(systemName: item.iconName)
                                            .foregroundStyle(.tint)
                                    }
                                    Spacer()
                                    Image(systemName: "chevron.right")
                                        .font(.footnote.weight(.semibold))
                                        .foregroundStyle(.tertiary)
                                        .accessibilityHidden(true)
                                }
                                .padding(.horizontal, 16)
                                .padding(.vertical, 10)
                                .frame(minHeight: 44)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .background(Color(uiColor: .secondarySystemGroupedBackground))
                }
            }
        }
        .padding(.top, 10)
        .padding(.bottom, 20)
    }

    @ViewBuilder
    private func destinationView(for title: String) -> some View {
        switch title {
        case String(localized: "SSH Setup"):
            SSHSetupView()
        case String(localized: "About App"):
            AppInfoView()
        default:
            Text(String(localized: "Page not found"))
        }
    }
}

#Preview {
    ContentView().environmentObject(AdvertisingConsent())
}
