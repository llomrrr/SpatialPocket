import UIKit

final class GlassKeyboardView: UIView {
    var onType: ((String) -> Void)?
    var onBackspace: (() -> Void)?
    var onSubmit: (() -> Void)?
    var onDismiss: (() -> Void)?

    private var isShift = false
    private var isNumbers = false
    private var isArabic = false
    private let previewLabel = UILabel()
    private let keysStack = UIStackView()
    private(set) var currentText: String = ""

    private let letterRows: [[String]] = [
        ["q","w","e","r","t","y","u","i","o","p"],
        ["a","s","d","f","g","h","j","k","l"],
        ["⇧","z","x","c","v","b","n","m","⌫"],
        ["123","ع","space",".com","Go"]
    ]

    // No shift in Arabic: the hamza forms sit beside the space bar instead.
    private let arabicRows: [[String]] = [
        ["ض","ص","ث","ق","ف","غ","ع","ه","خ","ح","ج"],
        ["ش","س","ي","ب","ل","ا","ت","ن","م","ك","ط"],
        ["ذ","ئ","ء","ؤ","ر","لا","ى","ة","و","ز","ظ","د","⌫"],
        ["123","EN","أ","إ","آ","space","؟",".com","Go"]
    ]

    private let numberRows: [[String]] = [
        ["1","2","3","4","5","6","7","8","9","0"],
        ["-","/",":",";","(",")","$","&","@"],
        ["#",".","?","!","'","\"","_","=","⌫"],
        ["ABC","space",".com","Go"]
    ]

    override init(frame: CGRect) {
        super.init(frame: frame)
        setupUI()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func setupUI() {
        backgroundColor = .clear
        layer.cornerRadius = 26
        layer.masksToBounds = true
        layer.borderWidth = 1.0
        layer.borderColor = UIColor.white.withAlphaComponent(0.24).cgColor

        let blur = UIVisualEffectView(effect: UIBlurEffect(style: .systemUltraThinMaterialDark))
        blur.translatesAutoresizingMaskIntoConstraints = false
        addSubview(blur)

        let topBar = UIStackView()
        topBar.axis = .horizontal
        topBar.spacing = 10
        topBar.alignment = .center
        topBar.translatesAutoresizingMaskIntoConstraints = false
        addSubview(topBar)

        let previewWrap = UIView()
        previewWrap.backgroundColor = UIColor.black.withAlphaComponent(0.32)
        previewWrap.layer.cornerRadius = 14
        previewWrap.layer.borderWidth = 1
        previewWrap.layer.borderColor = UIColor.white.withAlphaComponent(0.14).cgColor

        previewLabel.font = .systemFont(ofSize: 18, weight: .semibold)
        previewLabel.textColor = .white
        previewLabel.text = "Type here..."
        previewLabel.alpha = 0.65
        previewLabel.translatesAutoresizingMaskIntoConstraints = false
        previewWrap.addSubview(previewLabel)

        let clearBtn = makeIconButton(systemName: "xmark.circle.fill")
        clearBtn.addTarget(self, action: #selector(clearTapped), for: .touchUpInside)

        let closeBtn = makeIconButton(systemName: "keyboard.chevron.compact.down")
        closeBtn.addTarget(self, action: #selector(dismissTapped), for: .touchUpInside)

        topBar.addArrangedSubview(previewWrap)
        topBar.addArrangedSubview(clearBtn)
        topBar.addArrangedSubview(closeBtn)

        keysStack.axis = .vertical
        keysStack.spacing = 8
        keysStack.distribution = .fillEqually
        keysStack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(keysStack)

        NSLayoutConstraint.activate([
            blur.topAnchor.constraint(equalTo: topAnchor),
            blur.bottomAnchor.constraint(equalTo: bottomAnchor),
            blur.leadingAnchor.constraint(equalTo: leadingAnchor),
            blur.trailingAnchor.constraint(equalTo: trailingAnchor),
            topBar.topAnchor.constraint(equalTo: topAnchor, constant: 12),
            topBar.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            topBar.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16),
            topBar.heightAnchor.constraint(equalToConstant: 42),
            previewWrap.heightAnchor.constraint(equalToConstant: 40),
            previewLabel.leadingAnchor.constraint(equalTo: previewWrap.leadingAnchor, constant: 14),
            previewLabel.trailingAnchor.constraint(equalTo: previewWrap.trailingAnchor, constant: -14),
            previewLabel.centerYAnchor.constraint(equalTo: previewWrap.centerYAnchor),
            clearBtn.widthAnchor.constraint(equalToConstant: 38),
            clearBtn.heightAnchor.constraint(equalToConstant: 38),
            closeBtn.widthAnchor.constraint(equalToConstant: 42),
            closeBtn.heightAnchor.constraint(equalToConstant: 38),
            keysStack.topAnchor.constraint(equalTo: topBar.bottomAnchor, constant: 10),
            keysStack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            keysStack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
            keysStack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -14)
        ])

        rebuildKeys()
    }

    func setPreviewText(_ text: String) {
        currentText = text
        previewLabel.text = text.isEmpty ? "Type here..." : text
        previewLabel.alpha = text.isEmpty ? 0.55 : 1.0
    }

    private func makeIconButton(systemName: String) -> UIButton {
        let btn = UIButton(type: .custom)
        btn.setImage(UIImage(systemName: systemName), for: .normal)
        btn.tintColor = .white
        btn.backgroundColor = UIColor.white.withAlphaComponent(0.14)
        btn.layer.cornerRadius = 19
        return btn
    }

    private func rebuildKeys() {
        for v in keysStack.arrangedSubviews {
            keysStack.removeArrangedSubview(v)
            v.removeFromSuperview()
        }
        let rows = isNumbers ? numberRows : (isArabic ? arabicRows : letterRows)
        for row in rows {
            let rowStack = UIStackView()
            rowStack.axis = .horizontal
            rowStack.spacing = 7
            rowStack.distribution = .fill
            var letter: UIButton? // letters in a row share one width, whatever their shape
            for (i, label) in row.enumerated() {
                let isLanguage = i == 1 && (label == "ع" || label == "EN") && row[0] == "123"
                let btn = UIButton(type: .custom)
                let shown = (!isNumbers && !isArabic && isShift && label.count == 1) ? label.uppercased() : label
                btn.setTitle(shown, for: .normal)
                btn.titleLabel?.font = .systemFont(ofSize: label == "space" ? 16 : 20, weight: .semibold)
                btn.setTitleColor(label == "Go" ? .black : .white, for: .normal)
                btn.backgroundColor = (label == "Go")
                    ? UIColor.white.withAlphaComponent(0.92)
                    : (label == "⇧" && isShift ? UIColor.white.withAlphaComponent(0.36) : UIColor.white.withAlphaComponent(0.15))
                btn.layer.cornerRadius = 12
                btn.layer.borderWidth = 0.8
                btn.layer.borderColor = UIColor.white.withAlphaComponent(0.16).cgColor
                btn.accessibilityIdentifier = isLanguage ? "language" : label
                if isLanguage { btn.accessibilityLabel = isArabic ? "English keyboard" : "Arabic keyboard" }
                btn.addTarget(self, action: #selector(keyTapped(_:)), for: .touchUpInside)

                if label == "space" {
                    btn.widthAnchor.constraint(greaterThanOrEqualToConstant: 160).isActive = true
                    btn.setContentHuggingPriority(.init(1), for: .horizontal) // takes whatever the other keys leave
                } else if label == "Go" {
                    btn.widthAnchor.constraint(equalToConstant: 112).isActive = true
                } else if label == "⇧" || label == "⌫" || label == "123" || label == "ABC" || label == ".com" || isLanguage {
                    btn.widthAnchor.constraint(equalToConstant: 76).isActive = true
                }
                rowStack.addArrangedSubview(btn)
                if label.count <= 2, label != "Go", label != "⇧", label != "⌫", !isLanguage {
                    if row.contains("space") {
                        btn.widthAnchor.constraint(equalToConstant: 52).isActive = true
                    } else if let first = letter {
                        btn.widthAnchor.constraint(equalTo: first.widthAnchor).isActive = true
                    }
                    letter = letter ?? btn
                }
            }
            keysStack.addArrangedSubview(rowStack)
        }
    }

    @objc private func clearTapped() {
        while !currentText.isEmpty { currentText.removeLast(); onBackspace?() }
        setPreviewText("")
    }

    @objc private func dismissTapped() { onDismiss?() }

    @objc private func keyTapped(_ sender: UIButton) {
        let key = sender.accessibilityIdentifier ?? ""
        let orig = sender.backgroundColor
        UIView.animate(withDuration: 0.08, animations: {
            sender.transform = CGAffineTransform(scaleX: 0.93, y: 0.93)
            sender.backgroundColor = UIColor.white.withAlphaComponent(0.45)
        }) { _ in
            UIView.animate(withDuration: 0.12) {
                sender.transform = .identity
                sender.backgroundColor = orig
            }
        }
        switch key {
        case "⇧": isShift.toggle(); rebuildKeys()
        case "123": isNumbers = true; rebuildKeys()
        case "ABC": isNumbers = false; rebuildKeys()
        case "language": isArabic.toggle(); rebuildKeys()
        case "⌫":
            if !currentText.isEmpty { currentText.removeLast() }
            setPreviewText(currentText)
            onBackspace?()
        case "Go": onSubmit?()
        case "space":
            currentText.append(" ")
            setPreviewText(currentText)
            onType?(" ")
        default:
            let out = (!isNumbers && !isArabic && isShift && key.count == 1) ? key.uppercased() : key
            currentText.append(out)
            setPreviewText(currentText)
            onType?(out)
        }
    }
}
