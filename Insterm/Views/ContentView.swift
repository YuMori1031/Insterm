//
//  ContentView.swift
//  Insterm
//
//  Created by Yusuke Mori on 2023/11/01.
//

import SwiftUI
import UIKit

struct ContentView: View {
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var homeTopOffset: CGFloat = 0

    let items: [ContentModel] = [
        ContentModel(title: String(localized: "SSH Setup"), iconName: "apple.terminal.fill", section: String(localized: "Remote Access")),
        ContentModel(title: String(localized: "About App"), iconName: "info.square.fill", section: String(localized: "Information")),
    ]
    
    // グループ化したDictionaryの順番に頼らず、itemsでセクションが最初に現れる順に表示する。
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
            // ホームも遷移先と同じインラインのナビゲーションバーを使う。
            // バーを途中で追加すると、画面を押し出した後に安全領域が再計算され、本文が下へずれる。
            // 縦に収まる通常のホームは本文を上端に固定し、ナビゲーションバーに
            // スクロール位置の初期計算をさせない。横向きや大きな文字では一覧をスクロールできるようにする。
            Group {
                if verticalSizeClass == .compact || dynamicTypeSize.isAccessibilitySize {
                    ScrollView { menu }
                } else {
                    menu.offset(y: homeTopOffset)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(alignment: .top) {
                NavigationBarLayoutView { offset in
                    if homeTopOffset != offset { homeTopOffset = offset }
                }
            }
            .background(Color(uiColor: .systemGroupedBackground))
            .navigationTitle(Text(verbatim: "Insterm"))
            .navigationBarTitleDisplayMode(.inline)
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
                            NavigationLink(destination: destinationView(for: item.title)) {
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

    // 現在のメニューはローカライズした項目名で遷移を決める。項目を追加したときはここにも遷移先を追加する。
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

// AdMobが読み込み後に表示されると、UIKitのナビゲーションバーより下に古い余白が残る場合がある。
// 本文の上端と実際のバーの下端を同じ座標系で比較し、余分な差だけを取り除く。
struct NavigationBarLayoutView: UIViewRepresentable {
    var didMeasure: (CGFloat) -> Void

    func makeUIView(context: Context) -> Probe {
        let view = Probe()
        view.isUserInteractionEnabled = false
        return view
    }

    func updateUIView(_ view: Probe, context: Context) {
        view.didMeasure = didMeasure
        view.setNeedsLayout()
    }

    final class Probe: UIView {
        var didMeasure: ((CGFloat) -> Void)?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            setNeedsLayout()
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            // バナーとナビゲーションバーのレイアウトが完了した座標を読む。
            DispatchQueue.main.async { [weak self] in
                guard let self, let window else { return }
                var responder: UIResponder? = self
                while let current = responder {
                    if let controller = current as? UIViewController,
                       let navigation = controller.navigationController {
                        let bar = navigation.navigationBar
                        // 横向きの入力中など、意図的にバーを閉じる画面には補正を持ち越さない。
                        guard !navigation.isNavigationBarHidden else {
                            didMeasure?(0)
                            return
                        }
                        let barBottom = bar.convert(bar.bounds, to: window).maxY
                        let contentTop = convert(bounds, to: window).minY
                        didMeasure?(min(0, (barBottom - contentTop).rounded()))
                        return
                    }
                    responder = current.next
                }
            }
        }
    }
}

#Preview("ホーム") {
    ContentView().environmentObject(AdvertisingConsent())
}
