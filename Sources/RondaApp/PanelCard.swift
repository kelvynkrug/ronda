import CoreImage.CIFilterBuiltins
import RondaEngine
import RondaPanel
import SwiftUI

/// Liga o painel do iPhone, mostra como chegar nele e quem está pareado.
struct PanelCard: View {
    let panel: Panel
    @State private var couldNotUnpair = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Toggle(isOn: Binding { panel.isWanted } set: { panel.turn(on: $0) }) {
                HStack(spacing: 10) {
                    RowIcon(name: "iphone")
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Painel no iPhone").font(.system(size: 13, weight: .semibold))
                        Text(status.text).font(.system(size: 11.5)).foregroundStyle(status.color).fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .toggleStyle(.switch).controlSize(.mini).tint(Theme.menta)
            if case .on(let address) = panel.phase { if let pairedAt = panel.pairedAt, panel.code == nil { paired(pairedAt) } else { pairing(address) } }
        }
        .padding(10)
        .background(Theme.cartao, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .accessibilityElement(children: .contain)
        // Fora desta tela ninguém está lendo o código.
        .onDisappear { panel.withdrawCode() }
    }

    private var status: (text: String, color: Color) {
        switch panel.phase {
        case .off: ("Publica um endereço na sua rede do Tailscale para ver e encerrar daqui pelo celular. Nunca na internet.", Theme.mudo)
        case .starting: ("Publicando no Tailscale…", Theme.mudo)
        case .on: (panel.pairedAt == nil ? "No ar, esperando o iPhone" : "No ar", Theme.menta)
        case .failed(let reason): (reason, Theme.coral)
        }
    }

    private func paired(_ date: Date) -> some View {
        TimelineView(.periodic(from: .now, by: 30)) { context in
            HStack(spacing: 6) {
                VStack(alignment: .leading, spacing: 1) {
                    Text("iPhone pareado há \(Format.elapsed(from: date, to: context.date))").font(.system(size: 12, weight: .medium))
                    Text(couldNotUnpair ? "Não foi possível desparear" : panel.lastSeen.map { "Usado há \(Format.elapsed(from: $0, to: context.date))" } ?? "Ainda não usado desde que a Ronda abriu")
                        .font(.system(size: 11.5)).foregroundStyle(couldNotUnpair ? Theme.coral : Theme.mudo)
                }
                Spacer(minLength: 4)
                Button("Desparear") { couldNotUnpair = !panel.unpair() }.buttonStyle(ActionButtonStyle(kind: .plain)).hint("O iPhone para de funcionar na hora")
                Button("Parear outro") { panel.offerCode() }.buttonStyle(ActionButtonStyle(kind: .soft)).hint("Mostra um código novo. O iPhone atual sai quando o outro entrar.")
            }
            .padding(.leading, 40)
        }
    }

    private func pairing(_ address: URL) -> some View {
        HStack(alignment: .top, spacing: 14) {
            if let image = Self.square(address.absoluteString) {
                Image(nsImage: image).interpolation(.none).resizable().frame(width: 116, height: 116).padding(7)
                    .background(.white, in: RoundedRectangle(cornerRadius: 14, style: .continuous)).accessibilityLabel("Código QR do endereço \(address.absoluteString)")
            }
            VStack(alignment: .leading, spacing: 7) {
                Text("Aponte a câmera do iPhone, abra no Safari e use Compartilhar › Adicionar à Tela de Início. Depois abra a Ronda por lá e digite:")
                    .font(.system(size: 11.5)).foregroundStyle(Theme.mudo).fixedSize(horizontal: false, vertical: true)
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    if let code = panel.code, code.expiresAt > context.date {
                        let left = Int(code.expiresAt.timeIntervalSince(context.date).rounded(.up))
                        VStack(alignment: .leading, spacing: 1) {
                            Text(verbatim: "\(code.text.prefix(4))-\(code.text.suffix(4))").font(Theme.rounded(22)).monospaced().textSelection(.enabled)
                            Text("Vale por \(left / 60):\(String(format: "%02d", left % 60))").font(.system(size: 11.5)).monospacedDigit().foregroundStyle(Theme.mudo)
                        }
                    } else {
                        Button("Gerar código") { panel.offerCode() }.buttonStyle(ActionButtonStyle(kind: .filled))
                    }
                }
                if panel.pairedAt != nil {
                    Button("Manter o iPhone atual") { panel.withdrawCode() }.buttonStyle(ActionButtonStyle(kind: .plain)).padding(.leading, -6)
                }
            }
        }
    }

    private static func square(_ text: String) -> NSImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        guard let output = filter.outputImage, let image = CIContext().createCGImage(output, from: output.extent) else { return nil }
        return NSImage(cgImage: image, size: output.extent.size)
    }
}
