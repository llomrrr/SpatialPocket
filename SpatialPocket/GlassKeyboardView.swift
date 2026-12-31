import SwiftUI

struct GlassKeyboardView: View {
    @Binding var text: String
    let onType: (String) -> Void
    let onBackspace: () -> Void
    let onClear: () -> Void
    let onGo: () -> Void
    let onClose: () -> Void

    @State private var shift = false
    @State private var symbols = false

    private let alphaRows = [
        ["q","w","e","r","t","y","u","i","o","p"],
        ["a","s","d","f","g","h","j","k","l"],
        ["z","x","c","v","b","n","m","."]
    ]
    private let symRows = [
        ["1","2","3","4","5","6","7","8","9","0"],
        ["-","/",":",";","(",")","&","@","\""],
        [".",",","?","!","'","_","#","%"]
    ]

    var body: some View {
        VStack(spacing: 8) {
            HStack(spacing: 10) {
                Text(text.isEmpty ? "Type here..." : text)
                    .font(.system(size: 16, weight: .medium))
                    .foregroundColor(text.isEmpty ? .white.opacity(0.45) : .white)
                    .lineLimit(1)
                Spacer()
                if !text.isEmpty {
                    Button(action: onClear) {
                        Image(systemName: "xmark.circle.fill").font(.system(size: 18)).foregroundColor(.white.opacity(0.65))
                    }
                }
                Button(action: onClose) {
                    Image(systemName: "keyboard.chevron.compact.down").font(.system(size: 18)).foregroundColor(.white.opacity(0.9))
                }
            }
            .padding(.horizontal, 14).padding(.vertical, 8)
            .background(Color.white.opacity(0.08), in: Capsule())

            let rows = symbols ? symRows : alphaRows
            ForEach(0..<rows.count, id: \.self) { r in
                HStack(spacing: 6) {
                    if r == 2 && !symbols {
                        keyBtn(shift ? "SHIFT" : "shift", width: 64) { shift.toggle() }
                    }
                    ForEach(rows[r], id: \.self) { k in
                        let ch = (shift && !symbols) ? k.uppercased() : k
                        keyBtn(ch, width: 46) { onType(ch) }
                    }
                    if r == 2 {
                        keyBtn("⌫", width: 58, action: onBackspace)
                    }
                }
            }

            HStack(spacing: 8) {
                keyBtn(symbols ? "ABC" : "123", width: 68) { symbols.toggle() }
                keyBtn("space", width: 220) { onType(" ") }
                keyBtn(".com", width: 68) { onType(".com") }
                Button(action: onGo) {
                    Text("Go").font(.system(size: 15, weight: .bold))
                        .foregroundColor(.black)
                        .frame(width: 82, height: 42)
                        .background(Color.white, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
            }
        }
        .padding(14)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous).stroke(
            LinearGradient(colors: [Color.white.opacity(0.45), Color.white.opacity(0.08)], startPoint: .top, endPoint: .bottom), lineWidth: 1))
    }

    private func keyBtn(_ label: String, width: CGFloat, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(label)
                .font(.system(size: label.count > 1 ? 13 : 17, weight: .medium))
                .foregroundColor(.white)
                .frame(width: width, height: 42)
                .background(Color.white.opacity(0.15), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .hoverEffect(.highlight)
    }
}