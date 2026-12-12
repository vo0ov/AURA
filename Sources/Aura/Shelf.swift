import SwiftUI
import AppKit
import UniformTypeIdentifiers
import QuickLook

@MainActor
final class ShelfModel: ObservableObject {
    @Published private(set) var files: [URL] = []
    @Published private(set) var pins: [URL] = []
    var count: Int { files.count }

    private var sharing: NSSharingService?
    private let pinKey = "aura.shelf.pins"

    func start() {
        pins = (UserDefaults.standard.stringArray(forKey: pinKey) ?? [])
            .compactMap { URL(string: $0) }.filter { $0.isFileURL }
        files = pins
    }

    func add(_ urls: [URL]) {
        let incoming = urls.filter { $0.isFileURL }.map { $0.standardizedFileURL }
        guard !incoming.isEmpty else { return }
        var seen = Set<URL>()
        files = (incoming + files).filter { seen.insert($0).inserted }
    }

    @discardableResult
    func accept(_ providers: [NSItemProvider]) -> Bool {
        let type = UTType.fileURL.identifier
        let valid = providers.filter { $0.hasItemConformingToTypeIdentifier(type) }
        for provider in valid {
            provider.loadItem(forTypeIdentifier: type, options: nil) { [weak self] item, _ in
                let url: URL?
                if let value = item as? URL { url = value }
                else if let data = item as? Data { url = URL(dataRepresentation: data, relativeTo: nil) }
                else if let text = item as? String { url = URL(string: text) }
                else { url = nil }
                if let url, url.isFileURL {
                    Task { @MainActor in self?.add([url]) }
                }
            }
        }
        return !valid.isEmpty
    }

    func choose() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        NSApp.activate()
        panel.begin { [weak self] result in
            if result == .OK { self?.add(panel.urls) }
        }
    }

    func togglePin(_ url: URL) {
        if pins.contains(url) { pins.removeAll { $0 == url } }
        else { pins.append(url) }
        UserDefaults.standard.set(pins.map { $0.absoluteString }, forKey: pinKey)
    }

    func remove(_ url: URL) {
        if pins.contains(url) { togglePin(url) }
        files.removeAll { $0 == url }
    }

    func share(_ url: URL) {
        let service = NSSharingService(named: .sendViaAirDrop)
        guard let service, service.canPerform(withItems: [url]) else { NSSound.beep(); return }
        sharing = service
        service.perform(withItems: [url])
    }

}

@MainActor
struct ShelfPane: View {
    @ObservedObject var model: ShelfModel
    @AppStorage("english") private var english = false
    @State private var preview: URL?
    let isTargeted: Bool

    private func tr(_ ru: String, _ en: String) -> String { english ? en : ru }
    var body: some View {
        ZStack {
            if !model.files.isEmpty {
                tray.opacity(isTargeted ? 0 : 1)
            }
            if model.files.isEmpty || isTargeted {
                Button(action: model.choose) {
                    VStack(spacing: 8) {
                        Image(systemName: "tray.and.arrow.down").font(.system(size: 25))
                        Text(isTargeted
                            ? tr("Отпусти, чтобы добавить на полку", "Release to add to the shelf")
                            : tr("Перетащи сюда файлы или выбери в Finder", "Drop files here or choose in Finder"))
                            .foregroundStyle(isTargeted ? Color.white : Color.secondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .contentShape(Rectangle())
                    .overlay {
                        RoundedRectangle(cornerRadius: 16).strokeBorder(
                            Color.white.opacity(isTargeted ? 0.85 : 0.34),
                            style: StrokeStyle(lineWidth: isTargeted ? 1.5 : 1, dash: isTargeted ? [] : [5, 4]))
                    }
                }
                .accessibilityLabel(isTargeted
                    ? tr("Отпусти, чтобы добавить на полку", "Release to add to the shelf")
                    : tr("Выбрать файлы","Choose files"))
            }
        }
        .frame(width: 426, height: 151)
        .foregroundStyle(.white).font(.system(size: 12)).buttonStyle(.plain)
        .quickLookPreview($preview)
    }

    @ViewBuilder private func actions(_ url:URL) -> some View {
        Button(tr("Быстрый просмотр","Quick Look")) { preview = url }
        Button(tr("Показать в Finder","Show in Finder")) {
            NSWorkspace.shared.activateFileViewerSelecting([url])
        }
        Button("AirDrop") { model.share(url) }
        Divider()
        Button(model.pins.contains(url) ? tr("Открепить","Unpin") : tr("Закрепить","Pin")) {
            model.togglePin(url)
        }
        Button(tr("Убрать с полки","Remove from shelf")) { model.remove(url) }
    }

    private func row(_ url:URL) -> some View {
        HStack(spacing:10) {
            HStack(spacing:10) {
                Image(nsImage:NSWorkspace.shared.icon(forFile:url.path))
                    .resizable().scaledToFit().frame(width:32,height:32)
                Text(url.lastPathComponent).font(.system(size:14,weight:.medium))
                    .lineLimit(1).truncationMode(.middle)
                if model.pins.contains(url) { Image(systemName:"pin.fill").foregroundStyle(.secondary) }
                Spacer(minLength:0)
            }
            .contentShape(Rectangle())
            .onTapGesture { preview = url }
            .onDrag { NSItemProvider(object:url as NSURL) }
            .contextMenu { actions(url) }
            .help(tr("Нажми для просмотра","Click to preview"))
            Menu { actions(url) } label: {
                Image(systemName:"ellipsis").font(.system(size:15,weight:.bold))
                    .frame(width:30,height:30).background(.white.opacity(0.10),in:Circle())
            }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
             .accessibilityLabel(tr("Действия с файлом","File actions"))
            Button { model.remove(url) } label: {
                Image(systemName:"xmark").font(.system(size:12,weight:.semibold))
                    .frame(width:30,height:30).contentShape(Circle())
            }.help(tr("Убрать с полки","Remove from shelf"))
        }.padding(.horizontal,12).frame(height:46)
    }

    private var tray: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing:4) {
                    ForEach(model.files,id:\.self) { url in
                        row(url).id(url)
                    }
                }
            }.frame(maxHeight: .infinity)
            .onChange(of:model.files.first) { _,url in
                if let url { proxy.scrollTo(url,anchor:.top) }
            }
        }
    }
}