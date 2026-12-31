import SwiftUI

struct GlassKeyboardView: View {
    @Binding var text: String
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
                Text(text.isEmpty ? "Type URL or search..." : text)
                    .font(.system(size: 15, weight: .medium))
                    .foregroundColor(text.isEmpty ? .white.opacity(0.45) : .white)
                    .lineLimit(1)
                Spacer()
                if !text.isEmpty {
                    Button { text = "" } label: { Image(systemName: "xmark.circle.fill").foregroundColor(.white.opacity(0.6)) }
                }
                Button(action: onClose) {
                    Image(systemName: "keyboard.chevron.compact.down").foregroundColor(.white.opacity(0.85))
                }
            }
            .padding(.horizontal, 14).padding(.vertical, 8)
            .background(Color.white.opacity(0.08), in: Capsule())

            let rows = symbols ? symRows : alphaRows
            ForEach(0..<rows.count, id: \.self) { r in
                HStack(spacing: 6) {
                    if r == 2 && !symbols {
                        keyBtn(shift ? "SHIFT" : "shift", width: 52) { shift.toggle() }
                    }
                    ForEach(rows[r], id: \.self) { k in
                        let ch = (shift && !symbols) ? k.uppercased() : k
                        keyBtn(ch, width: 34) { text.append(ch) }
                    }
                    if r == 2 {
                        keyBtn("⌫", width: 46) { if !text.isEmpty { text.removeLast() } }
                    }
                }
            }

            HStack(spacing: 8) {
                keyBtn(symbols ? "ABC" : "123", width: 54) { symbols.toggle() }
                keyBtn("space", width: 170) { text.append(" ") }
                keyBtn(".com", width: 54) { text.append(".com") }
                Button(action: onGo) {
                    Text("Go").font(.system(size: 14, weight: .bold))
                        .foregroundColor(.black)
                        .frame(width: 64, height: 36)
                        .background(Color.white, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
            }
        }
        .padding(14)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous).stroke(
            LinearGradient(colors: [Color.white.opacity(0.45), Color.white.opacity(0.08)], startPoint: .top, endPoint: .bottom), lineWidth: 1))
        .shadow(color: .black.opacity(0.45), radius: 24, y: 12)
    }

    private func keyBtn(_ label: String, width: CGFloat, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(label)
                .font(.system(size: label.count > 1 ? 12 : 16, weight: .medium))
                .foregroundColor(.white)
                .frame(width: width, height: 36)
                .background(Color.white.opacity(0.14), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .hoverEffect(.highlight)
    }
}