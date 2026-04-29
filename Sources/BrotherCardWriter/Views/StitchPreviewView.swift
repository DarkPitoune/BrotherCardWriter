import SwiftUI

struct StitchPreviewView: View {
    let stitches: [Stitch]
    var emptyIcon: String = "scissors"
    var emptyText: String = "Aucun aperçu"

    var body: some View {
        Group {
            if stitches.isEmpty {
                ZStack {
                    Color(nsColor: .controlBackgroundColor)
                    VStack(spacing: 6) {
                        Image(systemName: emptyIcon)
                            .font(.title2)
                            .foregroundStyle(.tertiary)
                        Text(emptyText)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                    }
                    .padding()
                }
            } else {
                Canvas { ctx, size in
                    render(ctx: ctx, size: size)
                }
                .background(Color(nsColor: .controlBackgroundColor))
            }
        }
    }

    private func render(ctx: GraphicsContext, size: CGSize) {
        guard stitches.count > 1 else { return }

        let xs = stitches.map(\.x), ys = stitches.map(\.y)
        let minX = xs.min()!, maxX = xs.max()!
        let minY = ys.min()!, maxY = ys.max()!
        let dw = maxX - minX, dh = maxY - minY
        guard dw > 0 || dh > 0 else { return }

        let pad = 14.0
        let scale = min((size.width - 2*pad) / max(dw, 1),
                        (size.height - 2*pad) / max(dh, 1))
        let ox = pad + (size.width  - 2*pad - dw*scale) / 2
        let oy = pad + (size.height - 2*pad - dh*scale) / 2

        func pt(_ s: Stitch) -> CGPoint {
            CGPoint(x: ox + (s.x - minX) * scale,
                    y: oy + (s.y - minY) * scale)
        }

        // Group stitch segments by color index. The card's actual thread palette
        // isn't decoded yet — this is a visual-distinction palette so the user
        // can see where colors change.
        var stitchPathsByColor: [Int: Path] = [:]
        var jumpPath = Path()

        for idx in stitches.indices.dropFirst() {
            let a = stitches[idx - 1], b = stitches[idx]
            if b.isJump {
                jumpPath.move(to: pt(a)); jumpPath.addLine(to: pt(b))
            } else {
                var p = stitchPathsByColor[b.colorIndex] ?? Path()
                p.move(to: pt(a))
                p.addLine(to: pt(b))
                stitchPathsByColor[b.colorIndex] = p
            }
        }

        ctx.stroke(jumpPath, with: .color(.gray.opacity(0.2)), lineWidth: 0.5)
        for (idx, path) in stitchPathsByColor.sorted(by: { $0.key < $1.key }) {
            ctx.stroke(path, with: .color(Self.previewColor(for: idx)), lineWidth: 1.0)
        }
    }

    // Color palette for visually distinguishing color groups in the preview.
    // Index 0 keeps the legacy single-color blue so single-color designs render
    // identically to before.
    private static let palette: [Color] = [
        Color.blue.opacity(0.85),
        Color.red.opacity(0.85),
        Color.green.opacity(0.85),
        Color.orange.opacity(0.85),
        Color.purple.opacity(0.85),
        Color.teal.opacity(0.85),
        Color.pink.opacity(0.85),
        Color.brown.opacity(0.85),
    ]

    private static func previewColor(for index: Int) -> Color {
        palette[((index % palette.count) + palette.count) % palette.count]
    }
}
