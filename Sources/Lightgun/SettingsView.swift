import LightgunCore
import SwiftUI

/// Small print under a section, lined up with the section's left edge. Its last few words stay together, so it never ends on one alone.
struct Note: View {
    let text: String
    init(_ text: String) {
        var words = text.split(separator: " ").map(String.init), end = words.popLast() ?? ""
        while end.count < 12, let w = words.popLast() { end = w + "\u{A0}" + end }
        self.text = (words + [end]).joined(separator: " ")
    }
    var body: some View {
        Text(text).font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.leading).frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// One native button per option. A checkmark keeps the selection legible
/// when the active system tint and the preview happen to be the same.
private struct ChoiceTile<Picture: View>: View {
    let title: String
    let chosen: Bool
    var height: CGFloat = 74
    let choose: () -> Void
    @ViewBuilder var picture: () -> Picture
    @State private var hovered = false

    var body: some View {
        Button(action: choose) {
            VStack(spacing: 6) {
                ZStack {
                    Rectangle().fill(.linearGradient(
                        colors: [Color(white: 0.235), Color(white: 0.135)],
                        startPoint: .top, endPoint: .bottom))
                    picture()
                }
                .frame(height: height)
                .clipShape(.rect(cornerRadius: 10))
                .overlay {
                    RoundedRectangle(cornerRadius: 10)
                        .strokeBorder(chosen ? Color.accentColor : .primary.opacity(hovered ? 0.36 : 0.07),
                                      lineWidth: chosen ? 2.5 : 1)
                }
                .overlay(alignment: .topTrailing) {
                    if chosen {
                        Image(systemName: "checkmark.circle.fill")
                            .symbolRenderingMode(.palette).foregroundStyle(.white, .tint)
                            .font(.system(size: 15, weight: .semibold)).padding(6)
                    }
                }
                Text(title).font(.callout.weight(chosen ? .semibold : .regular)).lineLimit(1)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .accessibilityLabel(title).accessibilityAddTraits(chosen ? .isSelected : [])
    }
}

private struct EmptyDesign: View {
    var body: some View {
        Image(systemName: "nosign").font(.title2).foregroundStyle(Color(white: 0.69))
    }
}

private let choices = Array(repeating: GridItem(.flexible(), spacing: 11), count: 4)

private struct SizeControl: View {
    let title: String
    @Binding var value: Double
    let minimum: Double
    var body: some View {
        HStack(spacing: 10) {
            Text(title)
            Slider(value: Binding(get: { value }, set: { value = ($0 * 20).rounded() / 20 }),
                   in: minimum...1) { Text(title) }
                .labelsHidden().accessibilityValue(value.formatted(.percent.precision(.fractionLength(0))))
            Text(value, format: .percent.precision(.fractionLength(0)))
                .monospacedDigit().foregroundStyle(.secondary).frame(width: 41, alignment: .trailing)
            Button("Restore full size", systemImage: "arrow.counterclockwise") { value = 1 }
                .labelStyle(.iconOnly).buttonStyle(.borderless).disabled(value >= 0.999)
                .help("Restore full size")
        }
    }
}

struct CrosshairView: View {
    @Bindable var gun: GunSession
    var body: some View {
        Section {
            SizeControl(title: "Size", value: $gun.settings.crosshairScale, minimum: 0.25)
                .disabled(gun.crosshair == .none)
            LazyVGrid(columns: choices, spacing: 10) {
                ForEach(Crosshair.allCases) { design in
                    ChoiceTile(title: design.title, chosen: gun.crosshair == design, height: 54,
                               choose: { gun.crosshair = design }) {
                        if design == .none { EmptyDesign() }
                        else { CrosshairPicture(design: design, colour: Color(nsColor: gun.colour)).scaleEffect(0.69 * gun.settings.crosshairScale) }
                    }
                }
            }.padding(.vertical, 4)
        } header: {
            Text("Crosshair for \(gun.displayName)")
        }
        Section {
            Toggle(isOn: $gun.showShots) {
                Text("Show where each shot lands")
                Text("A dot in this gun’s colour stays for half a second.")
            }
        }
    }
}

/// One design at its real size.
struct CrosshairPicture: View {
    let design: Crosshair, colour: Color
    var body: some View {
        if let d = design.drawing {
            ZStack {
                Path(d.lines).stroke(colour, style: StrokeStyle(lineWidth: d.width, lineCap: .round, lineJoin: .round)); Path(d.shapes).fill(colour)
            }
            .frame(width: Crosshair.size, height: Crosshair.size)
        }
    }
}

struct ScreenView: View {
    @Bindable var model: AppModel

    private var selection: Binding<String> {
        Binding(get: { model.settings.anyScreen ? "" : model.screen?.permanentID ?? "" },
                set: { id in
                    model.settings.anyScreen = id.isEmpty
                    if !id.isEmpty { model.settings.display = id }
                })
    }

    var body: some View {
        Form {
            Section {
                DisplayMap(screens: model.screens, marks: model.settings.marks, markSize: model.settings.markScale, selection: selection)
                Picker("Aim at", selection: selection) {
                    Text("Any screen").tag("")
                    ForEach(model.screens, id: \.permanentID) { Text($0.localizedName).tag($0.permanentID) }
                }
                if let p = model.screenProblem { Label(p, systemImage: "exclamationmark.triangle").foregroundStyle(.secondary) }
            }
            Section {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 9), count: ScreenMarks.allCases.count), spacing: 8) {
                    ForEach(ScreenMarks.allCases) { m in
                        ChoiceTile(title: m.title, chosen: model.settings.marks == m, height: 49,
                                   choose: { model.settings.marks = m }) {
                            if m == .none { EmptyDesign() } else { MarkSample(marks: m) }
                        }
                        .accessibilityHint(m.note)
                    }
                }
                .padding(.vertical, 1)
                if model.settings.marks != .none {
                    SizeControl(title: "Mark size", value: $model.settings.markScale, minimum: ScreenMarks.minimumScale)
                }
            } header: {
                HStack {
                    Text("Screen marks")
                    Spacer()
                    if model.settings.marks != .none {
                        Picker("Show marks", selection: $model.settings.showMarks) {
                            ForEach(AppSettings.MarkTiming.allCases) { Text($0.title).tag($0) }
                        }
                        .labelsHidden().fixedSize().controlSize(.small)
                        .help("When needed hides the marks once the picture alone is enough to aim.")
                    }
                }
            } footer: {
                VStack(alignment: .leading, spacing: 4) {
                    Note(model.settings.marks.note)
                    if model.settings.marks != .none {
                        Note("Smaller marks are harder to detect. Increase the size if the gun loses track.")
                    }
                }
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Screen")
    }
}

/// A schematic of the Mac's actual display arrangement. Each miniature
/// uses the same pixel layout as the overlay. No screen contents are read.
private struct DisplayMap: View {
    let screens: [NSScreen]
    let marks: ScreenMarks
    let markSize: Double
    @Binding var selection: String

    var body: some View {
        let area = screens.reduce(CGRect.null) { $0.union($1.frame) }
        GeometryReader { proxy in
            let scale = min(proxy.size.width / max(1, area.width), proxy.size.height / max(1, area.height))
            ForEach(screens, id: \.permanentID) { screen in
                let frame = screen.frame
                let number = screens.firstIndex(of: screen) ?? 0
                let selected = selection.isEmpty || selection == screen.permanentID
                let label = screen.localizedName
                Button {
                    selection = screen.permanentID
                } label: {
                    ZStack {
                        LinearGradient(colors: [Color(red: 0.10, green: 0.22, blue: 0.48),
                                                Color(red: 0.27, green: 0.51, blue: 0.77)],
                                       startPoint: .topLeading, endPoint: .bottomTrailing)
                        if selected {
                            MarkLayout(marks: marks, markSize: markSize, screen: screen, index: selection.isEmpty ? number : 0)
                        }
                        Text(CGDisplayIsBuiltin(screen.displayID) != 0 ? "Built-in" : label)
                            .font(.caption.weight(.medium)).foregroundStyle(.white)
                            .lineLimit(2).multilineTextAlignment(.center)
                            .minimumScaleFactor(0.85).padding(.horizontal, 9)
                    }
                    .clipShape(.rect(cornerRadius: 5))
                    .overlay { RoundedRectangle(cornerRadius: 5).strokeBorder(.black.opacity(0.46)) }
                    .saturation(selected ? 1 : 0)
                    .opacity(selected ? 1 : 0.52)
                }
                .buttonStyle(.plain).help("Aim at \(label)")
                .accessibilityLabel(label).accessibilityAddTraits(selected ? .isSelected : [])
                .frame(width: max(1, frame.width * scale - 5), height: max(1, frame.height * scale - 5))
                .position(x: proxy.size.width / 2 + (frame.midX - area.midX) * scale,
                          y: proxy.size.height / 2 + (area.midY - frame.midY) * scale)
            }
        }
        .frame(height: 94)
        .padding(.vertical, 6)
    }
}

private struct MarkLayout: View {
    let marks: ScreenMarks
    let markSize: Double
    let screen: NSScreen
    let index: Int

    var body: some View {
        let w = Int(screen.frame.width * screen.backingScaleFactor)
        let h = Int(screen.frame.height * screen.backingScaleFactor)
        let blocks = marks.blocks(width: w, height: h, number: index, scale: markSize)
        Canvas { context, size in
            context.scaleBy(x: size.width / CGFloat(max(w, 1)), y: size.height / CGFloat(max(h, 1)))
            for b in blocks {
                let area = CGRect(x: b.x, y: b.y, width: b.width, height: b.height)
                context.fill(Path(area), with: .color(b.white ? .white : .black))
            }
        }
    }
}

/// Simplify the marks on tiny thumbnails. The larger display map above
/// renders the exact scaled plan, including its inner rings and cells.
private struct MarkSample: View {
    let marks: ScreenMarks
    var body: some View {
        let blocks = marks.blocks(width: 1920, height: 1080)
        Canvas { c, size in
            let rect = CGRect(origin: .zero, size: size).insetBy(dx: 9, dy: 8)
            c.fill(Path(roundedRect: rect, cornerRadius: 2), with: .color(.white.opacity(0.26)))
            guard let side = blocks.first?.width else { return }
            for b in blocks where b.width == side {
                let x = rect.minX + (Double(b.x) + Double(b.width) / 2) / 1920 * rect.width
                let y = rect.minY + (Double(b.y) + Double(b.height) / 2) / 1080 * rect.height
                let d: CGFloat = marks == .codes ? 6 : marks == .boxes ? 4 : 5
                let outer = CGRect(x: x - d / 2, y: y - d / 2, width: d, height: d)
                c.fill(Path(outer), with: .color(b.white ? .white : .black))
                c.fill(Path(outer.insetBy(dx: 1.2, dy: 1.2)), with: .color(b.white ? .black : .white))
            }
        }.padding(.horizontal, 1)
    }
}

struct PermissionsView: View {
    let model: AppModel
    @Environment(\.settingsVisible) private var visible
    var body: some View {
        Form {
            Section {
                VStack(alignment: .leading, spacing: 8) {
                    Image(systemName: "hand.raised.fill")
                        .font(.system(size: 26, weight: .medium))
                        .foregroundStyle(.tint)
                        .padding(.bottom, 3)
                    Text(model.simulated ? "Simulated guns" : "Access on this Mac")
                        .font(.title2.weight(.semibold))
                    Text(model.simulated
                         ? "Lightgun Preview uses two simulated guns and needs no permissions."
                         : "Camera and Screen Recording let Lightgun match your aim to the screen. Only allow clicking if you use Pointer on click or shortcuts that need it.")
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(9)
            }
            Section {
                ForEach(Permission.allCases) { p in
                    LabeledContent {
                        if model.simulated { Text("Not needed").foregroundStyle(.secondary) }
                        else if model.granted.contains(p) { Label("Allowed", systemImage: "checkmark.circle.fill").foregroundStyle(.green) }
                        else if model.needsRelaunch.contains(p) { Button("Reopen Lightgun") { model.relaunch() }.accessibilityLabel("Reopen Lightgun to finish allowing \(p.title)") }
                        else { Button("Allow…") { model.ask(p) }.accessibilityLabel("Allow \(p.title)") }
                    } label: {
                        HStack(alignment: .top, spacing: 12) {
                            Image(systemName: p == .camera ? "camera" : p == .screen ? "display" : "cursorarrow.click")
                                .font(.title3).foregroundStyle(.secondary).frame(width: 23)
                                .accessibilityHidden(true)
                            VStack(alignment: .leading, spacing: 4) {
                                Text(p.title).fontWeight(.medium)
                                Note(model.needsRelaunch.contains(p) ? "Allowed. Reopen Lightgun to start using it." : p.reason)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        .padding(.vertical, 5)
                    }
                }
            } footer: {
                if !model.simulated {
                    Note("macOS may ask you to quit and reopen Lightgun after you allow screen recording.")
                }
            }
        }
        .formStyle(.grouped).navigationTitle("Permissions")
        .task(id: visible) {
            guard !model.simulated, visible else { return }
            while !Task.isCancelled {
                await model.askAfresh()
                do { try await Task.sleep(for: .seconds(2)) } catch { return }
            }
        }
    }
}
