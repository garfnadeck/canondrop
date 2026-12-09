import SwiftUI

struct SplashScreenView: View {
    let theme: AppTheme
    let onFinished: () -> Void

    @State private var appeared = false
    @State private var lineExpanded = false
    @State private var progressFraction: CGFloat = 0

    private let canonRed = Color(red: 0.90, green: 0.10, blue: 0.18)

    private var appVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.3"
    }

    private var isLightTheme: Bool {
        theme == .daylightField
    }

    var body: some View {
        ZStack {
            theme.background
                .ignoresSafeArea()

            VStack {
                Text("STUDIO EDITION")
                    .font(.system(size: 10, weight: .medium, design: .monospaced))
                    .tracking(3.2)
                    .foregroundStyle(theme.secondaryText.opacity(0.75))
                    .opacity(appeared ? 1 : 0)
                    .padding(.top, 54)

                Spacer()

                VStack(spacing: 18) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 20, style: .continuous)
                            .fill(isLightTheme ? Color(red: 0.10, green: 0.10, blue: 0.13) : theme.surface)
                            .frame(width: 78, height: 78)
                            .overlay(
                                RoundedRectangle(cornerRadius: 20, style: .continuous)
                                    .strokeBorder(isLightTheme ? Color.black.opacity(0.12) : theme.border, lineWidth: 1)
                            )
                            .shadow(color: Color.black.opacity(isLightTheme ? 0.12 : 0.45), radius: 16, y: 6)

                        Canvas { context, size in
                            let cx = size.width / 2
                            let cy = size.height / 2
                            let radius = min(size.width, size.height) * 0.37

                            // Iconic Canon L Red Ring
                            let ringRect = CGRect(x: cx - radius, y: cy - radius, width: radius * 2, height: radius * 2)
                            context.stroke(
                                Path(ellipseIn: ringRect),
                                with: .color(canonRed),
                                style: StrokeStyle(lineWidth: 3.4, lineCap: .round)
                            )

                            // Transfer arrow + baseline
                            var arrow = Path()
                            arrow.move(to: CGPoint(x: cx, y: cy - radius * 0.44))
                            arrow.addLine(to: CGPoint(x: cx, y: cy + radius * 0.24))
                            arrow.move(to: CGPoint(x: cx - radius * 0.30, y: cy - radius * 0.02))
                            arrow.addLine(to: CGPoint(x: cx, y: cy + radius * 0.27))
                            arrow.addLine(to: CGPoint(x: cx + radius * 0.30, y: cy - radius * 0.02))
                            arrow.move(to: CGPoint(x: cx - radius * 0.34, y: cy + radius * 0.46))
                            arrow.addLine(to: CGPoint(x: cx + radius * 0.34, y: cy + radius * 0.46))

                            context.stroke(
                                arrow,
                                with: .color(.white),
                                style: StrokeStyle(lineWidth: 3.0, lineCap: .round, lineJoin: .round)
                            )
                        }
                        .frame(width: 56, height: 56)
                    }

                    VStack(spacing: 10) {
                        Text("CANONDROP")
                            .font(.system(size: 22, weight: .semibold, design: .default))
                            .tracking(4.0)
                            .foregroundStyle(theme.primaryText)

                        Rectangle()
                            .fill(canonRed)
                            .frame(width: 44, height: 2)
                            .scaleEffect(x: lineExpanded ? 1 : 0.01, y: 1, anchor: .center)
                            .opacity(lineExpanded ? 1 : 0)
                    }
                }
                .scaleEffect(appeared ? 1.0 : 0.92)
                .opacity(appeared ? 1.0 : 0.0)

                Spacer()

                VStack(spacing: 10) {
                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Capsule()
                                .fill(theme.primaryText.opacity(0.10))
                            Capsule()
                                .fill(canonRed)
                                .frame(width: max(0, geo.size.width * progressFraction))
                        }
                    }
                    .frame(width: 148, height: 2.5)

                    VStack(spacing: 5) {
                        Text("v\(appVersion) • CCAPI & LIGHTROOM")
                            .font(.system(size: 10, weight: .medium, design: .monospaced))
                            .tracking(1.4)
                            .foregroundStyle(theme.secondaryText.opacity(0.75))

                        Text("BY @TSBP")
                            .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                            .tracking(2.8)
                            .foregroundStyle(theme.primaryText.opacity(0.72))
                    }
                }
                .padding(.bottom, 44)
            }
        }
        .onAppear {
            withAnimation(.easeOut(duration: 0.55)) {
                appeared = true
            }
            withAnimation(.easeOut(duration: 0.65).delay(0.15)) {
                lineExpanded = true
            }
            withAnimation(.easeInOut(duration: 0.95)) {
                progressFraction = 1.0
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.05) {
                onFinished()
            }
        }
    }
}
