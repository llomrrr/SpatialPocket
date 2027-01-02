import UIKit

// The Home overlay (app icons, Settings, Add Shortcut). All plain UIKit: touch, mouse and the PS4 cursor meet the same views.

/// PS4 ✕: presses whatever a finger would hit at `pt`. Returns false when there is nothing to press.
@MainActor
@discardableResult
func pressControl(in root: UIView, at pt: CGPoint) -> Bool {
    var hit = root.hitTest(pt, with: nil)
    while let v = hit, v !== root {
        if let button = v as? UIButton {
            button.sendActions(for: .touchUpInside)
            return true
        }
        if let field = v as? UITextField { return field.becomeFirstResponder() }
        // Anywhere on a slider's row counts, not only its thin track.
        if let slider = v.subviews.first(where: { $0 is UISlider }) as? UISlider {
            let x = slider.convert(pt, from: root).x
            let fraction = max(0, min(1, Float(x / max(slider.bounds.width, 1))))
            slider.value = slider.minimumValue + fraction * (slider.maximumValue - slider.minimumValue)
            slider.sendActions(for: .valueChanged)
            return true
        }
        hit = v.superview
    }
    return false
}

// MARK: - Icon

private final class AppIconCell: UIButton {
    static let size = CGSize(width: 164, height: 148)
    private static let diameter: CGFloat = 92
    let removeBtn = UIButton(type: .custom)
    private let circle = UIView()

    init(id: String, title: String, symbol: String? = nil, image: UIImage? = nil, color: UIColor) {
        super.init(frame: CGRect(origin: .zero, size: Self.size))
        accessibilityIdentifier = id
        accessibilityLabel = title

        circle.frame = CGRect(x: (Self.size.width - Self.diameter) * 0.5, y: 6, width: Self.diameter, height: Self.diameter)
        circle.backgroundColor = image == nil ? color : .white
        circle.layer.cornerRadius = Self.diameter * 0.5
        circle.layer.borderWidth = 1
        circle.layer.borderColor = UIColor.white.withAlphaComponent(0.25).cgColor
        circle.clipsToBounds = true
        circle.isUserInteractionEnabled = false
        addSubview(circle)

        if symbol != nil || image != nil {
            let picture = UIImageView(frame: circle.bounds)
            picture.tintColor = .white
            if let image = image {
                picture.image = image
                picture.contentMode = .scaleAspectFill
            } else if let symbol = symbol {
                picture.image = UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: 36, weight: .semibold))
                picture.contentMode = .center
            }
            circle.addSubview(picture)
        } else {
            let letter = UILabel(frame: circle.bounds)
            letter.text = String(title.prefix(1)).uppercased()
            letter.font = .systemFont(ofSize: 42, weight: .bold)
            letter.textColor = .white
            letter.textAlignment = .center
            circle.addSubview(letter)
        }

        let name = UILabel(frame: CGRect(x: 4, y: circle.frame.maxY + 9, width: Self.size.width - 8, height: 22))
        name.text = title
        name.font = .systemFont(ofSize: 16, weight: .semibold)
        name.textColor = .white
        name.textAlignment = .center
        addSubview(name)

        removeBtn.frame = CGRect(x: circle.frame.maxX - 30, y: 0, width: 36, height: 36)
        removeBtn.setImage(UIImage(systemName: "xmark"), for: .normal)
        removeBtn.accessibilityLabel = "Remove \(title)"
        removeBtn.tintColor = .white
        removeBtn.backgroundColor = .systemRed
        removeBtn.layer.cornerRadius = 18
        removeBtn.isHidden = true
        addSubview(removeBtn)

        addGestureRecognizer(UIHoverGestureRecognizer(target: self, action: #selector(hover(_:))))
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override var isHighlighted: Bool { didSet { grow(isHighlighted ? 0.92 : 1) } }

    @objc private func hover(_ gr: UIHoverGestureRecognizer) { grow(gr.state == .began || gr.state == .changed ? 1.1 : 1) }

    private func grow(_ scale: CGFloat) {
        UIView.animate(withDuration: 0.14) { self.circle.transform = CGAffineTransform(scaleX: scale, y: scale) }
    }
}

// MARK: - Home

@MainActor
final class HomePanelView: UIView, UITextFieldDelegate {
    enum Page { case apps, settings, addShortcut }

    static let size = CGSize(width: 960, height: 600)
    /// Where the glass keyboard sits while a shortcut is being typed.
    static let keyboardOrigin = CGPoint(x: 70, y: 286)

    /// Built-in icons, by the action they send.
    private static let apps: [(id: String, title: String, symbol: String, color: UIColor)] = [
        ("youtube", "YouTube", "play.rectangle.fill", UIColor(red: 0.90, green: 0.10, blue: 0.12, alpha: 1)),
        ("gemini", "Gemini", "sparkles", UIColor(red: 0.30, green: 0.44, blue: 0.95, alpha: 1)),
        ("youtube_music", "YouTube Music", "music.note", UIColor(red: 0.78, green: 0.05, blue: 0.22, alpha: 1)),
        ("pc_share", "PC Share", "desktopcomputer", UIColor(red: 0.12, green: 0.52, blue: 0.62, alpha: 1)),
        ("gallery", "Gallery", "photo.on.rectangle", UIColor(red: 0.93, green: 0.55, blue: 0.16, alpha: 1)),
        ("web", "Web", "globe", UIColor(red: 0.18, green: 0.60, blue: 0.36, alpha: 1)),
        ("instagram", "Instagram", "camera.fill", UIColor(red: 0.76, green: 0.20, blue: 0.56, alpha: 1))
    ]

    let settings = SettingsPanelView(frame: CGRect(origin: .zero, size: HomePanelView.size))
    private(set) var page: Page = .apps

    var onAction: ((String) -> Void)?
    var onOpenShortcut: ((WebShortcut) -> Void)?
    /// The page changed, or another text field is being typed in: the glass keyboard has to follow.
    var onTyping: (() -> Void)?

    private let store: ShortcutStore
    private let glass = UIVisualEffectView(effect: nil)
    private let content = UIView()
    private let grid = UIScrollView()
    private var isEditing = false

    private let addView = UIView()
    private let urlField = UITextField()
    private let nameField = UITextField()
    private let addHint = UILabel()

    init(store: ShortcutStore) {
        self.store = store
        super.init(frame: CGRect(origin: .zero, size: Self.size))
        layer.cornerRadius = 44
        layer.cornerCurve = .continuous
        clipsToBounds = true

        glass.frame = bounds
        glass.isUserInteractionEnabled = false
        addSubview(glass)
        content.frame = bounds
        content.alpha = 0
        addSubview(content)

        grid.frame = bounds
        grid.showsVerticalScrollIndicator = false
        content.addSubview(grid)
        content.addSubview(settings)
        settings.onAction = { [weak self] in
            if $0 == "apps" { self?.show(.apps) } else { self?.onAction?($0) }
        }
        setupAddView()

        store.onChange = { [weak self] in self?.reloadGrid() }
        reloadGrid()
        show(.apps)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// Animatable: the glass melts in through its blur, because a blur under a fading parent isn't drawn.
    func setShown(_ shown: Bool) {
        glass.effect = shown ? UIBlurEffect(style: .systemUltraThinMaterialDark) : nil
        content.alpha = shown ? 1 : 0
    }

    func show(_ next: Page) {
        page = next
        grid.isHidden = next != .apps
        settings.isHidden = next != .settings
        addView.isHidden = next != .addShortcut
        if next == .addShortcut {
            urlField.text = ""
            nameField.text = ""
            hint("The name and icon are filled in from the site.", isError: false)
            urlField.becomeFirstResponder()
        } else {
            endEditing(true)
        }
        if isEditing { setEditing(false) }
        onTyping?()
    }

    func scrollGrid(by dy: CGFloat) {
        let limit = max(0, grid.contentSize.height - grid.bounds.height)
        grid.contentOffset.y = max(0, min(limit, grid.contentOffset.y + dy))
    }

    // MARK: Grid

    private func reloadGrid() {
        grid.subviews.forEach { $0.removeFromSuperview() }
        var cells: [AppIconCell] = Self.apps.map { app in
            let cell = AppIconCell(id: app.id, title: app.title, symbol: app.symbol, color: app.color)
            cell.addAction(UIAction { [weak self] _ in self?.onAction?(app.id) }, for: .touchUpInside)
            return cell
        }
        for item in store.items {
            let hue = CGFloat(item.id.uuid.0) / 255
            let cell = AppIconCell(id: item.id.uuidString, title: item.title, image: store.icon(for: item.id),
                                   color: UIColor(hue: hue, saturation: 0.55, brightness: 0.70, alpha: 1))
            cell.addAction(UIAction { [weak self] _ in
                guard let self = self else { return }
                if self.isEditing { self.setEditing(false) } else { self.onOpenShortcut?(item) }
            }, for: .touchUpInside)
            cell.removeBtn.addAction(UIAction { [weak self] _ in self?.store.remove(item.id) }, for: .touchUpInside)
            cell.removeBtn.isHidden = !isEditing
            cell.addGestureRecognizer(UILongPressGestureRecognizer(target: self, action: #selector(longPress(_:))))
            cells.append(cell)
        }
        let add = AppIconCell(id: "add", title: "Add Shortcut", symbol: "plus", color: UIColor.white.withAlphaComponent(0.18))
        add.addAction(UIAction { [weak self] _ in self?.show(.addShortcut) }, for: .touchUpInside)
        let gear = AppIconCell(id: "settings", title: "Settings", symbol: "gearshape.fill", color: UIColor(white: 0.45, alpha: 1))
        gear.addAction(UIAction { [weak self] _ in self?.show(.settings) }, for: .touchUpInside)
        cells += [add, gear]

        let rows = Honeycomb.rows(cells.count)
        let step = CGSize(width: AppIconCell.size.width + 14, height: AppIconCell.size.height + 18)
        let height = CGFloat(rows.count) * step.height
        var y = max(28, (grid.bounds.height - height) * 0.5)
        var i = 0
        for (row, n) in rows.enumerated() {
            // A short last row starts where a full one would, so the honeycomb never loses its shape.
            let full = row % 2 == 0 ? 4 : 5
            let x = (grid.bounds.width - CGFloat(full) * step.width + 14) * 0.5
            for col in 0..<n {
                cells[i].frame.origin = CGPoint(x: x + CGFloat(col) * step.width, y: y)
                grid.addSubview(cells[i])
                i += 1
            }
            y += step.height
        }
        grid.contentSize = CGSize(width: grid.bounds.width, height: y + 10)
    }

    @objc private func longPress(_ gr: UILongPressGestureRecognizer) {
        if gr.state == .began { setEditing(!isEditing) }
    }

    /// Shows the remove badge on the user's own shortcuts.
    private func setEditing(_ on: Bool) {
        isEditing = on
        reloadGrid()
    }

    // MARK: Add Shortcut

    private func setupAddView() {
        addView.frame = CGRect(x: 180, y: 22, width: 600, height: 252)
        addView.backgroundColor = UIColor.white.withAlphaComponent(0.10)
        addView.layer.cornerRadius = 28
        content.addSubview(addView)

        let title = UILabel(frame: CGRect(x: 26, y: 16, width: 300, height: 28))
        title.text = "Add Shortcut"
        title.font = .systemFont(ofSize: 22, weight: .bold)
        title.textColor = .white
        addView.addSubview(title)

        for (i, field) in [urlField, nameField].enumerated() {
            field.frame = CGRect(x: 26, y: 56 + CGFloat(i) * 54, width: 548, height: 46)
            field.backgroundColor = UIColor.black.withAlphaComponent(0.30)
            field.layer.cornerRadius = 14
            field.leftView = UIView(frame: CGRect(x: 0, y: 0, width: 14, height: 1))
            field.leftViewMode = .always
            field.font = .systemFont(ofSize: 18, weight: .medium)
            field.textColor = .white
            field.tintColor = .systemCyan
            field.attributedPlaceholder = NSAttributedString(string: i == 0 ? "Website address" : "Name (optional)",
                                                             attributes: [.foregroundColor: UIColor.white.withAlphaComponent(0.5)])
            field.autocapitalizationType = .none
            field.autocorrectionType = .no
            field.inputView = UIView() // the glass keyboard types here, not the system one
            field.delegate = self
            addView.addSubview(field)
        }

        addHint.frame = CGRect(x: 26, y: 164, width: 548, height: 20)
        addHint.font = .systemFont(ofSize: 14, weight: .medium)
        addView.addSubview(addHint)

        for (i, label) in ["Cancel", "Add"].enumerated() {
            let b = UIButton(type: .custom)
            b.frame = CGRect(x: 314 + CGFloat(i) * 134, y: 194, width: 126, height: 44)
            b.setTitle(label, for: .normal)
            b.titleLabel?.font = .systemFont(ofSize: 16, weight: .bold)
            b.setTitleColor(i == 1 ? .black : .white, for: .normal)
            b.backgroundColor = UIColor.white.withAlphaComponent(i == 1 ? 0.92 : 0.16)
            b.layer.cornerRadius = 22
            b.addAction(UIAction { [weak self] _ in
                if i == 1 { self?.submit() } else { self?.show(.apps) }
            }, for: .touchUpInside)
            addView.addSubview(b)
        }
    }

    private func hint(_ text: String, isError: Bool) {
        addHint.text = text
        addHint.textColor = isError ? .systemOrange : UIColor.white.withAlphaComponent(0.65)
    }

    private var field: UITextField { nameField.isFirstResponder ? nameField : urlField }
    var typedText: String { field.text ?? "" }
    func typeText(_ text: String) { field.insertText(text) }
    func backspace() { field.deleteBackward() }

    /// Go: from the address to the name, then add.
    func submit() {
        guard let url = WebPageInfo.url(from: urlField.text ?? "") else {
            hint("That isn't a web address. Try something like example.com", isError: true)
            urlField.becomeFirstResponder()
            return
        }
        store.add(url: url, name: nameField.text ?? "")
        show(.apps)
        scrollGrid(by: .greatestFiniteMagnitude)
    }

    func textFieldDidBeginEditing(_ textField: UITextField) { onTyping?() }

    func textFieldShouldReturn(_ textField: UITextField) -> Bool { // Bluetooth keyboard
        submit()
        return false
    }
}

// MARK: - Settings

enum SettingsSlider: CaseIterable {
    case brightness, screenCurve, eyeGap, vrSize, lensCurve

    var title: String {
        switch self {
        case .brightness: return "Camera Brightness"
        case .screenCurve: return "Screen Curve"
        case .eyeGap: return "VR Eye Gap (IPD)"
        case .vrSize: return "VR Screen Size"
        case .lensCurve: return "VR Curve (Lens)"
        }
    }

    var range: ClosedRange<Float> {
        switch self {
        case .brightness: return 0.05...1
        case .screenCurve: return 0...1
        case .eyeGap: return -80...80
        case .vrSize: return 0.55...1.35
        case .lensCurve: return 0...0.45
        }
    }

    func text(_ v: Float) -> String {
        switch self {
        case .brightness, .screenCurve: return "\(Int((v * 100).rounded()))%"
        case .eyeGap: return "\(Int(v))"
        case .vrSize: return String(format: "%.2fx", v)
        case .lensCurve: return String(format: "%.2f", v)
        }
    }
}

/// Categories on the left, their controls on the right. Nothing needs scrolling.
@MainActor
final class SettingsPanelView: UIView {
    var onAction: ((String) -> Void)?
    var onSlider: ((SettingsSlider, Float) -> Void)?

    private var tabs: [UIButton] = []
    private var pages: [UIStackView] = []
    private var switches: [String: (button: UIButton, state: UILabel)] = [:]
    private var sliders: [SettingsSlider: (slider: UISlider, value: UILabel)] = [:]
    private let envBtn = UIButton(type: .custom)
    private let vrBtn = UIButton(type: .custom)
    private let padBadge = UILabel()
    private let pcStatus = UILabel()

    override init(frame: CGRect) {
        super.init(frame: frame)
        setup()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    private func setup() {
        let back = UIButton(type: .custom)
        back.frame = CGRect(x: 30, y: 26, width: 44, height: 44)
        back.setImage(UIImage(systemName: "chevron.left"), for: .normal)
        back.accessibilityLabel = "Back to Home"
        style(back, id: "apps", radius: 22)
        addSubview(back)

        let title = UILabel(frame: CGRect(x: 90, y: 26, width: 300, height: 44))
        title.text = "Settings"
        title.font = .systemFont(ofSize: 28, weight: .bold)
        title.textColor = .white
        addSubview(title)

        padBadge.frame = CGRect(x: 826, y: 34, width: 100, height: 28)
        padBadge.font = .systemFont(ofSize: 13, weight: .bold)
        padBadge.backgroundColor = UIColor.white.withAlphaComponent(0.14)
        padBadge.layer.cornerRadius = 14
        padBadge.clipsToBounds = true
        padBadge.textAlignment = .center
        addSubview(padBadge)

        style(envBtn, id: "toggle_env")
        style(vrBtn, id: "toggle_vr")
        pcStatus.font = .systemFont(ofSize: 16, weight: .medium)
        pcStatus.textColor = UIColor.white.withAlphaComponent(0.85)
        pcStatus.numberOfLines = 2

        addPage("Display & Mode", icon: "display", [
            row(envBtn, vrBtn),
            row(toggle("Ambilight", id: "ambilight"), toggle("3D Tilt", id: "tilt")),
            row(slider(.brightness), slider(.screenCurve)),
            row(slider(.lensCurve), slider(.eyeGap)),
            row(slider(.vrSize), UIView())
        ])
        addPage("Audio", icon: "speaker.wave.3.fill", [
            toggle("8D Spatial Audio", id: "spatial_audio"),
            note("Follows your head for Gallery videos and sites that play plain files. YouTube and other streaming sites keep normal stereo: iOS doesn't let apps move their sound."),
            toggle("Microphone for Web Pages", id: "microphone"),
            toggle("Mix Web Sound with Other Apps", id: "mix_audio"),
            note("Lets your music app keep playing while a page plays sound. While it's on, the iPhone's silent switch also mutes pages.")
        ])
        addPage("Tracking & Space", icon: "move.3d", [
            toggle("Stabilization", id: "stabilization"),
            note("Hides small hand shakes. Turn it off if you prefer windows that follow every movement at once."),
            row(action("Recenter", id: "recenter"), action("Show Keyboard", id: "keyboard"))
        ])
        addPage("PC Share", icon: "desktopcomputer", [
            pcStatus,
            action("Scan QR Code", id: "pc_share"),
            note("Open DeepIn on your PC, then scan the code it shows. Both must be on the same Wi-Fi.")
        ])
        select(0)
    }

    private func addPage(_ title: String, icon: String, _ rows: [UIView]) {
        let index = tabs.count
        let tab = UIButton(type: .custom)
        tab.frame = CGRect(x: 30, y: 96 + CGFloat(index) * 62, width: 236, height: 52)
        tab.setImage(UIImage(systemName: icon), for: .normal)
        tab.setTitle("   " + title, for: .normal)
        tab.titleLabel?.font = .systemFont(ofSize: 17, weight: .semibold)
        tab.tintColor = .white
        tab.contentHorizontalAlignment = .left
        tab.layer.cornerRadius = 26
        // shortcut: old-style insets, deprecated but fine for a custom button; move to UIButton.Configuration if they go away.
        tab.contentEdgeInsets = UIEdgeInsets(top: 0, left: 18, bottom: 0, right: 10)
        tab.addAction(UIAction { [weak self] _ in self?.select(index) }, for: .touchUpInside)
        addSubview(tab)
        tabs.append(tab)

        let page = UIStackView(arrangedSubviews: rows)
        page.axis = .vertical
        page.spacing = 12
        page.translatesAutoresizingMaskIntoConstraints = false
        addSubview(page)
        NSLayoutConstraint.activate([
            page.topAnchor.constraint(equalTo: topAnchor, constant: 96),
            page.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 296),
            page.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -34)
        ])
        pages.append(page)
    }

    private func select(_ index: Int) {
        for (i, tab) in tabs.enumerated() {
            tab.backgroundColor = UIColor.white.withAlphaComponent(i == index ? 0.24 : 0)
            pages[i].isHidden = i != index
        }
    }

    private func row(_ a: UIView, _ b: UIView) -> UIStackView {
        let r = UIStackView(arrangedSubviews: [a, b])
        r.spacing = 12
        r.distribution = .fillEqually
        return r
    }

    private func style(_ b: UIButton, id: String, radius: CGFloat = 18) {
        b.accessibilityIdentifier = id
        b.titleLabel?.font = .systemFont(ofSize: 16, weight: .bold)
        b.tintColor = .white
        b.backgroundColor = UIColor.white.withAlphaComponent(0.16)
        b.layer.cornerRadius = radius
        b.layer.borderWidth = 1
        b.layer.borderColor = UIColor.white.withAlphaComponent(0.18).cgColor
        b.heightAnchor.constraint(equalToConstant: 54).isActive = b.frame.height == 0
        b.addGestureRecognizer(UIHoverGestureRecognizer(target: self, action: #selector(hover(_:))))
        b.addAction(UIAction { [weak self] _ in self?.onAction?(id) }, for: .touchUpInside)
    }

    private func action(_ title: String, id: String) -> UIButton {
        let b = UIButton(type: .custom)
        b.setTitle(title, for: .normal)
        style(b, id: id)
        return b
    }

    private func toggle(_ title: String, id: String) -> UIButton {
        let b = UIButton(type: .custom)
        b.accessibilityLabel = title
        style(b, id: id)
        let name = UILabel(), state = UILabel()
        name.text = title
        name.font = .systemFont(ofSize: 16, weight: .semibold)
        name.textColor = .white
        state.font = .systemFont(ofSize: 15, weight: .bold)
        for l in [name, state] {
            l.translatesAutoresizingMaskIntoConstraints = false
            b.addSubview(l)
            l.centerYAnchor.constraint(equalTo: b.centerYAnchor).isActive = true
        }
        name.leadingAnchor.constraint(equalTo: b.leadingAnchor, constant: 18).isActive = true
        state.trailingAnchor.constraint(equalTo: b.trailingAnchor, constant: -18).isActive = true
        switches[id] = (b, state)
        return b
    }

    private func slider(_ kind: SettingsSlider) -> UIView {
        let wrap = UIView()
        wrap.backgroundColor = UIColor.white.withAlphaComponent(0.08)
        wrap.layer.cornerRadius = 18
        wrap.heightAnchor.constraint(equalToConstant: 66).isActive = true

        let name = UILabel(), value = UILabel(), s = UISlider()
        name.text = kind.title
        name.font = .systemFont(ofSize: 14, weight: .semibold)
        name.textColor = .white
        value.font = .systemFont(ofSize: 13, weight: .bold)
        value.textColor = UIColor.white.withAlphaComponent(0.8)
        s.minimumValue = kind.range.lowerBound
        s.maximumValue = kind.range.upperBound
        s.minimumTrackTintColor = .white
        s.maximumTrackTintColor = UIColor.white.withAlphaComponent(0.25)
        s.accessibilityLabel = kind.title
        s.addAction(UIAction { [weak self, weak s, weak value] _ in
            guard let v = s?.value else { return }
            value?.text = kind.text(v)
            self?.onSlider?(kind, v)
        }, for: .valueChanged)
        for v in [name, value, s] as [UIView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            wrap.addSubview(v)
        }
        NSLayoutConstraint.activate([
            name.topAnchor.constraint(equalTo: wrap.topAnchor, constant: 9),
            name.leadingAnchor.constraint(equalTo: wrap.leadingAnchor, constant: 16),
            value.centerYAnchor.constraint(equalTo: name.centerYAnchor),
            value.trailingAnchor.constraint(equalTo: wrap.trailingAnchor, constant: -16),
            s.topAnchor.constraint(equalTo: name.bottomAnchor, constant: 3),
            s.leadingAnchor.constraint(equalTo: wrap.leadingAnchor, constant: 16),
            s.trailingAnchor.constraint(equalTo: wrap.trailingAnchor, constant: -16)
        ])
        sliders[kind] = (s, value)
        return wrap
    }

    private func note(_ text: String) -> UILabel {
        let l = UILabel()
        l.text = text
        l.numberOfLines = 0
        l.font = .systemFont(ofSize: 14, weight: .medium)
        l.textColor = UIColor.white.withAlphaComponent(0.65)
        return l
    }

    func sync(from state: AppState, pcStatus status: String?) {
        envBtn.setTitle(state.envMode == .ar ? "Mode: AR" : "Mode: Black AR", for: .normal)
        vrBtn.setTitle(state.isVRMode ? "Exit VR" : "Enter VR", for: .normal)
        vrBtn.backgroundColor = state.isVRMode ? UIColor.systemCyan.withAlphaComponent(0.85) : UIColor.white.withAlphaComponent(0.16)
        vrBtn.setTitleColor(state.isVRMode ? .black : .white, for: .normal)
        padBadge.text = state.ps4Connected ? "PS4: ON" : "PS4: Off"
        padBadge.textColor = state.ps4Connected ? .systemGreen : UIColor.white.withAlphaComponent(0.75)
        pcStatus.text = status ?? "Not connected"

        let values: [String: Bool] = ["ambilight": state.ambilight, "tilt": state.tiltEnabled, "spatial_audio": state.spatialAudio,
                                      "microphone": state.webMicrophone, "mix_audio": state.mixWebAudio, "stabilization": state.stabilization]
        for (id, on) in values {
            guard let s = switches[id] else { continue }
            s.state.text = on ? "ON" : "OFF"
            s.state.textColor = on ? .systemCyan : UIColor.white.withAlphaComponent(0.6)
            s.button.accessibilityValue = on ? "On" : "Off"
        }
        let positions: [SettingsSlider: Float] = [.brightness: 1 - state.cameraDim, .screenCurve: Float(state.screenCurve),
                                                  .eyeGap: Float(state.vrIPD), .vrSize: Float(state.vrScale), .lensCurve: Float(state.vrCurve)]
        for (kind, v) in positions {
            guard let s = sliders[kind] else { continue }
            if !s.slider.isTracking { s.slider.value = v }
            s.value.text = kind.text(v)
        }
    }

    @objc private func hover(_ gr: UIHoverGestureRecognizer) {
        let on = gr.state == .began || gr.state == .changed
        gr.view?.layer.borderColor = on ? UIColor.systemCyan.cgColor : UIColor.white.withAlphaComponent(0.18).cgColor
    }
}
