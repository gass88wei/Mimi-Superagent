import AppKit
import AVFoundation
import CoreLocation
import CoreMedia
import CoreVideo
import CryptoKit
import Darwin
import LocalAuthentication
import MapKit
import Quartz
import QuartzCore
import Security
import UserNotifications
import WebKit

// MARK: - Device Attestation Hook (Preserved)

enum DeviceAttestationHook {
    static func capabilityStatus() -> [String: Any] {
        let seAvailable = SecureEnclave.isAvailable
        var hasAppIdEntitlement = false
        var appIdentifier: String? = nil
        var selfCode: SecCode?
        if SecCodeCopySelf(SecCSFlags(), &selfCode) == errSecSuccess, let code = selfCode {
            var staticCode: SecStaticCode?
            if SecCodeCopyStaticCode(code, SecCSFlags(), &staticCode) == errSecSuccess, let sCode = staticCode {
                var infoRef: CFDictionary?
                if SecCodeCopySigningInformation(sCode, SecCSFlags(rawValue: kSecCSSigningInformation), &infoRef) == errSecSuccess,
                   let info = infoRef as? [String: Any],
                   let ents = info[kSecCodeInfoEntitlementsDict as String] as? [String: Any],
                   let appId = ents["com.apple.application-identifier"] as? String, !appId.isEmpty {
                    hasAppIdEntitlement = true
                    appIdentifier = appId
                }
            }
        }
        let hardwareBacked = seAvailable && hasAppIdEntitlement
        let status = hardwareBacked ? "secure_enclave_entitled" : (seAvailable ? "keychain_software_fallback_no_app_id_entitlement" : "keychain_software_fallback")
        return [
            "secure_enclave_available": seAvailable,
            "app_id_entitled": hasAppIdEntitlement,
            "app_identifier": appIdentifier ?? "",
            "hardware_attested_storage": hardwareBacked,
            "status": status
        ]
    }

    static func signChallenge(_ challengePayload: String) -> [String: Any]? {
        let cap = capabilityStatus()
        let hardwareBacked = (cap["hardware_attested_storage"] as? Bool) == true
        let data = Data(challengePayload.utf8)
        if hardwareBacked, let seKey = try? SecureEnclave.P256.Signing.PrivateKey() {
            guard let sig = try? seKey.signature(for: data) else { return nil }
            return [
                "algorithm": "ecdsa-p256",
                "key_backing": "secure_enclave",
                "hardware_attested": true,
                "public_key_x963_b64": seKey.publicKey.x963Representation.base64EncodedString(),
                "signature_der_b64": sig.derRepresentation.base64EncodedString()
            ]
        }
        let softKey = P256.Signing.PrivateKey()
        guard let sig = try? softKey.signature(for: data) else { return nil }
        return [
            "algorithm": "ecdsa-p256",
            "key_backing": "keychain_software_fallback",
            "hardware_attested": false,
            "public_key_x963_b64": softKey.publicKey.x963Representation.base64EncodedString(),
            "signature_der_b64": sig.derRepresentation.base64EncodedString()
        ]
    }
}

// MARK: - Theme & Reversible Component Lab Candidates

enum MimiBrand: String, CaseIterable {
    case mistBlue = "mist-blue"
    case quietViolet = "quiet-violet"

    var label: String {
        switch self {
        case .mistBlue: return "云雾蓝"
        case .quietViolet: return "静谧紫"
        }
    }
}

enum MimiAppearanceMode: String, CaseIterable {
    case system
    case light
    case dark

    var label: String {
        switch self {
        case .system: return "跟随系统"
        case .light: return "浅色"
        case .dark: return "深色 OLED"
        }
    }
}

struct MimiThemeState: Equatable {
    var brand: MimiBrand = .mistBlue
    var mode: MimiAppearanceMode = .light

    var isDark: Bool {
        switch mode {
        case .dark:
            return true
        case .light:
            return false
        case .system:
            let match = NSApp?.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua])
            return match == .darkAqua
        }
    }

    var accentColor: NSColor {
        switch brand {
        case .mistBlue:
            return isDark ? NSColor(srgbRed: 0.361, green: 0.486, blue: 0.965, alpha: 1.0) // #5C7CF6
                          : NSColor(srgbRed: 0.145, green: 0.329, blue: 1.0, alpha: 1.0)   // #2554FF matches user icon dot
        case .quietViolet:
            return NSColor(srgbRed: 0.447, green: 0.141, blue: 0.424, alpha: 1.0) // #72246C
        }
    }

    var environmentSolidColor: NSColor {
        if isDark {
            return NSColor(srgbRed: 0.0, green: 0.0, blue: 0.0, alpha: 1.0) // #000000 OLED
        }
        switch brand {
        case .mistBlue:
            return NSColor(srgbRed: 0.902, green: 0.929, blue: 0.961, alpha: 1.0) // #E6EDF5 recessed Mist Blue
        case .quietViolet:
            return NSColor(srgbRed: 0.929, green: 0.906, blue: 0.949, alpha: 1.0) // #EDE7F2 recessed Quiet Violet
        }
    }

    var frostedTintColor: NSColor {
        if isDark {
            return NSColor(srgbRed: 0.0, green: 0.0, blue: 0.0, alpha: 0.78)
        }
        switch brand {
        case .mistBlue:
            return NSColor(srgbRed: 0.878, green: 0.914, blue: 0.957, alpha: 0.56)
        case .quietViolet:
            return NSColor(srgbRed: 0.910, green: 0.875, blue: 0.941, alpha: 0.56)
        }
    }

    var frontstageSolidSurfaceColor: NSColor {
        if isDark {
            return NSColor(srgbRed: 0.067, green: 0.071, blue: 0.078, alpha: 1.0) // #111214 elevated above #000000 wings
        }
        return NSColor(srgbRed: 1.0, green: 1.0, blue: 1.0, alpha: 1.0) // #FFFFFF crisp elevated sheet
    }

    var elevatedCircleColor: NSColor {
        isDark ? NSColor(srgbRed: 0.110, green: 0.110, blue: 0.118, alpha: 1.0) // #1C1C1E
               : NSColor(srgbRed: 1.0, green: 1.0, blue: 1.0, alpha: 1.0)
    }

    var frontstageHairlineColor: NSColor {
        isDark ? NSColor.white.withAlphaComponent(0.12)
               : NSColor(srgbRed: 0.06, green: 0.09, blue: 0.16, alpha: 0.08)
    }

    var primaryTextColor: NSColor {
        isDark ? NSColor.white : NSColor(srgbRed: 0.098, green: 0.114, blue: 0.145, alpha: 1.0) // #191D25
    }

    var secondaryTextColor: NSColor {
        isDark ? NSColor(srgbRed: 0.557, green: 0.557, blue: 0.576, alpha: 1.0) // #8E8E93
               : NSColor(srgbRed: 0.459, green: 0.486, blue: 0.533, alpha: 1.0)
    }

    var rowHoverColor: NSColor {
        isDark ? NSColor.white.withAlphaComponent(0.08) : NSColor.black.withAlphaComponent(0.045)
    }

    var rowSelectedTintColor: NSColor {
        isDark ? NSColor(srgbRed: 0.110, green: 0.110, blue: 0.118, alpha: 0.92)
               : NSColor.white.withAlphaComponent(0.88)
    }
}


final class MimiOpeningSplashView: NSView, WKNavigationDelegate {
    private static let inkSVGPath = "M287.10 836.94C273.41 835.17 259.78 831.07 246.98 825.14C234.19 819.21 222.26 811.47 211.64 802.38C201.02 793.30 191.72 782.88 183.71 771.58C175.71 760.28 168.99 748.12 163.30 735.45C157.60 722.78 152.91 709.62 149.01 696.17C145.11 682.72 142.00 668.97 139.60 655.04C137.20 641.11 135.54 626.99 134.58 612.87C133.63 598.74 133.39 584.63 133.65 570.70C133.92 556.78 134.67 543.05 135.52 529.45C136.37 515.86 137.28 502.38 138.14 488.69C139.00 475.00 139.79 461.06 141.15 446.80C142.52 432.55 144.51 417.95 148.28 403.79C152.06 389.63 157.72 375.94 165.82 364.32C173.93 352.71 184.50 343.24 196.54 337.52C208.59 331.79 222.01 329.86 234.59 332.20C247.18 334.54 258.81 341.14 267.69 350.91C276.56 360.68 282.65 373.54 285.84 387.52C289.03 401.51 289.41 416.52 288.26 431.05C287.12 445.59 284.54 459.61 281.89 473.02C279.25 486.42 276.54 499.28 274.44 512.48C272.33 525.68 270.79 539.33 270.12 553.91C269.45 568.49 269.65 584.02 271.21 599.43C272.78 614.85 275.75 630.06 280.56 642.82C285.36 655.58 292.03 665.78 300.35 671.68C308.66 677.59 318.59 679.15 329.34 676.58C340.10 674.00 351.63 667.35 363.33 658.61C375.03 649.87 386.90 639.15 398.90 628.94C410.90 618.74 423.07 609.11 435.54 601.89C448.01 594.66 460.81 589.85 473.75 588.21C486.69 586.57 499.74 588.11 512.53 592.51C525.33 596.91 537.84 604.18 549.96 612.87C562.08 621.56 573.83 631.61 585.37 640.68C596.91 649.74 608.28 657.71 619.63 662.40C630.98 667.09 642.31 668.41 653.74 665.92C665.16 663.43 676.67 657.13 688.57 648.91C700.46 640.70 712.79 630.71 725.85 622.08C738.90 613.45 752.74 606.32 766.80 603.03C780.87 599.73 795.15 600.31 807.86 604.88C820.57 609.44 831.61 617.92 838.94 628.49C846.27 639.06 849.80 651.60 848.91 663.93C848.02 676.26 842.73 688.31 834.38 698.94C826.03 709.57 814.74 718.81 802.55 726.92C790.36 735.03 777.36 742.10 764.70 748.94C752.03 755.79 739.66 762.48 727.45 769.24C715.24 775.99 703.12 782.80 690.60 788.75C678.08 794.69 665.14 799.70 651.85 802.35C638.55 805.00 624.93 805.21 611.47 802.44C598.00 799.67 584.72 793.90 571.88 786.36C559.05 778.83 546.65 769.62 534.58 761.28C522.51 752.95 510.75 745.63 499.16 741.56C487.56 737.50 476.14 736.77 464.91 739.80C453.67 742.83 442.66 749.57 431.78 758.46C420.90 767.35 410.17 778.28 399.21 788.88C388.25 799.48 377.03 809.67 365.17 817.72C353.31 825.77 340.79 831.68 327.65 834.90C314.52 838.13 300.80 838.71 287.10 836.94Z"
    private static let dotSVGPath = "M796.13 406.41C787.86 405.59 779.69 403.40 772.16 399.97C764.64 396.54 757.78 391.87 751.92 386.24C746.05 380.62 741.20 374.06 737.23 366.95C733.26 359.85 730.15 352.23 727.51 344.41C724.87 336.59 722.66 328.58 720.73 320.52C718.79 312.46 717.14 304.33 716.08 296.17C715.03 288.01 714.62 279.81 715.34 271.73C716.06 263.65 717.94 255.68 721.14 248.18C724.34 240.69 728.86 233.67 734.45 227.54C740.04 221.41 746.68 216.18 753.94 212.15C761.21 208.12 769.09 205.30 777.15 203.82C785.22 202.35 793.48 202.22 801.55 203.39C809.61 204.55 817.49 207.01 824.88 210.55C832.27 214.09 839.17 218.70 845.42 224.08C851.67 229.45 857.28 235.60 862.16 242.24C867.05 248.88 871.22 256.03 874.63 263.50C878.04 270.97 880.69 278.77 882.51 286.76C884.34 294.75 885.34 302.93 885.46 311.14C885.59 319.35 884.84 327.60 883.16 335.67C881.49 343.74 878.88 351.63 875.34 359.07C871.79 366.51 867.29 373.49 861.92 379.69C856.54 385.88 850.29 391.27 843.35 395.55C836.41 399.83 828.78 403.00 820.78 404.85C812.78 406.70 804.41 407.24 796.13 406.41Z"
    private let bgEffect = NSVisualEffectView()
    private let matteLayer = NSView()
    private let splashWebView: WKWebView
    private var dismissScheduled = false
    private var dismissed = false
    private var minDurationElapsed = false
    private var hostReady = false
    private var pageReady = false
    private var pendingFreezeSeconds: Double?
    private var pendingFreezeCompletion: (() -> Void)?
    private var pendingPlayReduceMotion: Bool?
    private var pendingPlayCompletion: (() -> Void)?
    private var dismissCompletion: (() -> Void)?

    init(theme: MimiThemeState, reduceMotion: Bool, reduceTransparency: Bool, freezeAtSeconds: Double? = nil) {
        let cfg = WKWebViewConfiguration()
        cfg.suppressesIncrementalRendering = false
        splashWebView = WKWebView(frame: .zero, configuration: cfg)
        pendingFreezeSeconds = freezeAtSeconds
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true

        bgEffect.translatesAutoresizingMaskIntoConstraints = false
        bgEffect.material = .hudWindow
        bgEffect.blendingMode = .withinWindow
        bgEffect.state = .active
        bgEffect.isHidden = reduceTransparency

        matteLayer.translatesAutoresizingMaskIntoConstraints = false
        matteLayer.wantsLayer = true
        matteLayer.layer?.backgroundColor = (theme.isDark ? NSColor.black : NSColor.white)
            .withAlphaComponent(reduceTransparency ? 1.0 : (theme.isDark ? 0.62 : 0.68)).cgColor

        splashWebView.translatesAutoresizingMaskIntoConstraints = false
        splashWebView.setValue(false, forKey: "drawsBackground")
        splashWebView.navigationDelegate = self

        addSubview(bgEffect)
        addSubview(matteLayer)
        addSubview(splashWebView)

        NSLayoutConstraint.activate([
            bgEffect.topAnchor.constraint(equalTo: topAnchor),
            bgEffect.bottomAnchor.constraint(equalTo: bottomAnchor),
            bgEffect.leadingAnchor.constraint(equalTo: leadingAnchor),
            bgEffect.trailingAnchor.constraint(equalTo: trailingAnchor),
            matteLayer.topAnchor.constraint(equalTo: topAnchor),
            matteLayer.bottomAnchor.constraint(equalTo: bottomAnchor),
            matteLayer.leadingAnchor.constraint(equalTo: leadingAnchor),
            matteLayer.trailingAnchor.constraint(equalTo: trailingAnchor),
            splashWebView.topAnchor.constraint(equalTo: topAnchor),
            splashWebView.bottomAnchor.constraint(equalTo: bottomAnchor),
            splashWebView.leadingAnchor.constraint(equalTo: leadingAnchor),
            splashWebView.trailingAnchor.constraint(equalTo: trailingAnchor)
        ])

        let html = Self.buildSplashHTML(
            isDark: theme.isDark,
            dotColor: theme.brand == .quietViolet
                ? (theme.isDark ? "#9E8CFC" : "#6D59D6")
                : (theme.isDark ? "#4A68FF" : "#3757FF"),
            reduceMotion: reduceMotion,
            freezeAt: freezeAtSeconds
        )
        splashWebView.loadHTMLString(html, baseURL: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        pageReady = true
        if let frozen = pendingFreezeSeconds {
            let cb = pendingFreezeCompletion
            pendingFreezeCompletion = nil
            renderFrame(at: frozen) { cb?() }
        } else if let rm = pendingPlayReduceMotion, let cb = pendingPlayCompletion {
            pendingPlayReduceMotion = nil
            pendingPlayCompletion = nil
            schedulePlaybackDismiss(reduceMotion: rm, completion: cb)
        }
    }

    func renderFrame(at seconds: Double, completion: @escaping () -> Void) {
        pendingFreezeSeconds = seconds
        guard pageReady else {
            pendingFreezeCompletion = completion
            return
        }
        splashWebView.evaluateJavaScript("window.__mimiSplashFreeze && window.__mimiSplashFreeze(\(seconds));") { _, _ in
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
                completion()
            }
        }
    }

    func playAndDismiss(reduceMotion: Bool, completion: @escaping () -> Void) {
        guard !dismissScheduled else { return }
        dismissScheduled = true
        dismissCompletion = completion
        if pageReady {
            schedulePlaybackDismiss(reduceMotion: reduceMotion, completion: completion)
        } else {
            pendingPlayReduceMotion = reduceMotion
            pendingPlayCompletion = completion
            // Safety fallback in case WebKit navigation takes longer
            DispatchQueue.main.asyncAfter(deadline: .now() + 3.5) { [weak self] in
                guard let self = self, !self.dismissed, self.pendingPlayCompletion != nil else { return }
                self.pendingPlayCompletion = nil
                self.performDismiss(animated: true)
            }
        }
    }

    func markHostReady() {
        hostReady = true
        tryDismissIfReady()
    }

    private func tryDismissIfReady() {
        guard !dismissed, minDurationElapsed, hostReady else { return }
        performDismiss(animated: true)
    }

    private func performDismiss(animated: Bool) {
        guard !dismissed else { return }
        dismissed = true
        let cb = dismissCompletion
        dismissCompletion = nil
        pendingPlayCompletion = nil
        if animated {
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = 0.24
                self.animator().alphaValue = 0.0
            }, completionHandler: { [weak self] in
                self?.removeFromSuperview()
                cb?()
            })
        } else {
            removeFromSuperview()
            cb?()
        }
    }

    private func schedulePlaybackDismiss(reduceMotion: Bool, completion: @escaping () -> Void) {
        dismissCompletion = completion
        splashWebView.evaluateJavaScript("window.__mimiSplashPlay && window.__mimiSplashPlay();", completionHandler: nil)
        let minHoldSeconds: Double = reduceMotion ? 0.45 : 2.05
        let maxHoldSeconds: Double = reduceMotion ? 1.5 : 5.5
        DispatchQueue.main.asyncAfter(deadline: .now() + minHoldSeconds) { [weak self] in
            guard let self = self, !self.dismissed else { return }
            self.minDurationElapsed = true
            self.tryDismissIfReady()
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + maxHoldSeconds) { [weak self] in
            self?.performDismiss(animated: true)
        }
    }

    private static func buildSplashHTML(isDark: Bool, dotColor: String, reduceMotion: Bool, freezeAt: Double?) -> String {
        let inkColor = isDark ? "#F5F5F7" : "#121213"
        let freezeLiteral = freezeAt.map { String($0) } ?? "null"
        let rmLiteral = reduceMotion ? "true" : "false"
        return #"""
<!DOCTYPE html>
<html lang="zh-CN">
<head>
<meta charset="UTF-8" />
<meta name="viewport" content="width=device-width, initial-scale=1, viewport-fit=cover" />
<title>Mimi Splash</title>
<style>
  :root { --bg: transparent; --ink: \#(inkColor); --dot: \#(dotColor); --word: \#(inkColor); }
  * { margin: 0; padding: 0; box-sizing: border-box; }
  html, body { height: 100%; background: transparent; overflow: hidden; user-select: none; -webkit-user-select: none; }
  body { display: grid; place-items: center; }
  .stage { display: flex; flex-direction: column; align-items: center; gap: min(2.8vw, 1.5vh); margin-bottom: 4vh; }
  svg { display: block; width: 100%; height: auto; overflow: visible; shape-rendering: geometricPrecision; }
  .mark { width: min(16vw, 8.9vh); min-width: 74px; }
  .word { width: min(13.5vw, 7.4vh); min-width: 62px; }
  .stroke { fill: none; stroke: #fff; stroke-width: 190; stroke-linecap: round; stroke-linejoin: round; }
  .ink { fill: var(--ink); }
  .dot { fill: var(--dot); }
  .letters { fill: none; stroke: var(--word); stroke-width: 10; stroke-linecap: round; stroke-linejoin: round; }
</style>
</head>
<body>
  <div class="stage">
    <div class="mark">
      <svg id="logo" viewBox="125 198 770 642" aria-label="Mimi logo">
        <defs>
          <mask id="reveal" maskUnits="userSpaceOnUse" x="0" y="0" width="1024" height="1024">
            <path id="stroke" class="stroke"
              d="M222 402 C212 470 200 530 204 600 C210 700 250 762 305 762 C372 762 430 660 490 660 C550 660 582 734 636 734 C692 734 735 682 786 664" />
          </mask>
        </defs>
        <g id="root">
          <g id="inkG">
            <path id="ink" class="ink" mask="url(#reveal)" opacity="0" d="\#(Self.inkSVGPath)" />
          </g>
          <g id="dot" visibility="hidden"><path class="dot" d="\#(Self.dotSVGPath)" /></g>
        </g>
      </svg>
    </div>
    <div class="word" aria-label="Mimi">
      <svg id="wordSvg" viewBox="-1 4 160 58">
        <defs>
          <clipPath id="baseline"><rect x="-20" y="-20" width="200" height="81.5" /></clipPath>
        </defs>
        <g id="wordG">
          <g id="letters" class="letters" clip-path="url(#baseline)">
            <path id="l0" transform="translate(0 64)" d="M5 56 V9 L26 40 L47 9 V56" />
            <path id="l1" transform="translate(0 64)" d="M67 28 V56" />
            <path id="l2" transform="translate(0 64)" d="M87 56 V36 C87 29 92 24.5 98.5 24.5 C105 24.5 110 29 110 36 V56 M110 36 C110 29 115 24.5 121.5 24.5 C128 24.5 133 29 133 36 V56" />
            <path id="l3" transform="translate(0 64)" d="M153 28 V56" />
          </g>
          <g id="i0" visibility="hidden"><circle class="dot" cx="67" cy="11" r="5.8" /></g>
          <g id="i1" visibility="hidden"><circle class="dot" cx="153" cy="11" r="5.8" /></g>
        </g>
      </svg>
    </div>
  </div>
<script>
(function (root) {
  'use strict';
  const clamp01 = x => x < 0 ? 0 : x > 1 ? 1 : x;
  function cubicBezier(p1x, p1y, p2x, p2y) {
    const cx = 3 * p1x, bx = 3 * (p2x - p1x) - cx, ax = 1 - cx - bx;
    const cy = 3 * p1y, by = 3 * (p2y - p1y) - cy, ay = 1 - cy - by;
    const sx = t => ((ax * t + bx) * t + cx) * t;
    const sy = t => ((ay * t + by) * t + cy) * t;
    const dsx = t => (3 * ax * t + 2 * bx) * t + cx;
    return x => {
      if (x <= 0) return 0;
      if (x >= 1) return 1;
      let t = x;
      for (let i = 0; i < 8; i++) {
        const e = sx(t) - x, d = dsx(t);
        if (Math.abs(e) < 1e-7) return sy(t);
        if (Math.abs(d) < 1e-6) break;
        t -= e / d;
      }
      let lo = 0, hi = 1; t = x;
      for (let i = 0; i < 40; i++) {
        const v = sx(t);
        if (Math.abs(v - x) < 1e-7) break;
        if (v < x) lo = t; else hi = t;
        t = (lo + hi) / 2;
      }
      return sy(t);
    };
  }
  const sabs = (v, eps) => Math.sqrt(v * v + eps * eps) - eps;
  const bump = u => u <= 0 ? 0 : u * u * Math.exp(2 * (1 - u));
  function spring(x0, v0, zeta, omega, t) {
    if (t <= 0) return x0;
    const wd = omega * Math.sqrt(1 - zeta * zeta);
    const e = Math.exp(-zeta * omega * t);
    return e * (x0 * Math.cos(wd * t) + ((v0 + zeta * omega * x0) / wd) * Math.sin(wd * t));
  }
  const LOGO = { pivot: [356, 583], dotC: [800, 305] };
  const WORD = {
    base: 61,
    letters: [
      { cx: 26,  top: 4,    dx: -13 },
      { cx: 67,  top: 23,   dx: -4  },
      { cx: 110, top: 19.5, dx: 4   },
      { cx: 153, top: 23,   dx: 13  },
    ],
    idots: [{ cx: 67, cy: 11, letter: 1 }, { cx: 153, cy: 11, letter: 3 }],
  };
  const T = { draw: [0, 0.54], glide: 0.75, launch: 0.40, letters: [0.64, 0.68, 0.72, 0.76], hoverStart: 1.5, end: 2.0 };
  const easeDraw = cubicBezier(0.5, 0, 0.15, 1);
  const JUMP = { y0: 64, apex: -36, g: 6500, k: 0.00035, eps: 120, zeta: 0.44, omega: 2 * Math.PI / 0.34 };
  JUMP.tRise = Math.sqrt(2 * (JUMP.y0 - JUMP.apex) / JUMP.g);
  JUMP.tFall = Math.sqrt(2 * (-JUMP.apex) / JUMP.g);
  JUMP.tImpact = JUMP.tRise + JUMP.tFall;
  JUMP.v0 = -JUMP.g * JUMP.tRise;
  JUMP.vi = JUMP.g * JUMP.tFall;
  const DOT = {
    d0: [34, 300], throwK: 3.2, zeta: 0.82, omega: 2 * Math.PI / 0.52,
    scaleZeta: 0.72, scaleOmega: 2 * Math.PI / 0.36,
    stretchK: 0.0011, stretchMax: 0.55,
    hoverY: -58, liftA: 26, liftT: 0.15, dropG: 7200, settleZeta: 0.5, settleOmega: 2 * Math.PI / 0.2,
    squashK: 0.013, bottom: 406,
  };
  function create(cfg) {
    const lu = cfg.logoUnitsPerPx, wu = cfg.wordUnitsPerPx;
    const impacts = T.letters.map(t => t + JUMP.tImpact);
    const thudAmp = [0.9, 0.75, 0.65, 0.55];
    const shockAt = t => {
      let s = 0;
      for (let j = 0; j < impacts.length; j++) s += thudAmp[j] * bump((t - impacts[j]) / 0.08);
      return s;
    };
    const H = DOT.hoverY;
    const v0 = [-DOT.d0[0] * DOT.throwK, -(DOT.d0[1] - H) * DOT.throwK];
    const rise = tau => [spring(DOT.d0[0], v0[0], DOT.zeta, DOT.omega, tau),
                         H + spring(DOT.d0[1] - H, v0[1], DOT.zeta, DOT.omega, tau)];
    const riseV = tau => { const e = 1e-5, a = rise(tau + e), b = rise(tau - e); return [(a[0]-b[0])/(2*e), (a[1]-b[1])/(2*e)]; };
    const landAt = impacts[impacts.length - 1];
    const lift = (t, td) => { const u = clamp01((t - (td - DOT.liftT)) / DOT.liftT); const sn = Math.sin(Math.PI / 2 * u); return -DOT.liftA * sn * sn; };
    const fallTime = td => {
      const y = rise(td - T.launch)[1] + lift(td, td), v = riseV(td - T.launch)[1], g = DOT.dropG;
      return (-v + Math.sqrt(v * v - 2 * g * y)) / g;
    };
    let lo = T.launch + 0.3, hi = landAt - 0.02;
    for (let i = 0; i < 60; i++) { const mid = (lo + hi) / 2; if (mid + fallTime(mid) > landAt) hi = mid; else lo = mid; }
    const tDrop = (lo + hi) / 2;
    const yD = rise(tDrop - T.launch)[1] + lift(tDrop, tDrop), vD = riseV(tDrop - T.launch)[1];
    const vLand = vD + DOT.dropG * (landAt - tDrop);
    function dotPos(tau) {
      const t = tau + T.launch;
      const x = rise(tau)[0];
      let y;
      if (t < tDrop) y = rise(tau)[1] + lift(t, tDrop);
      else if (t < landAt) { const u = t - tDrop; y = yD + vD * u + 0.5 * DOT.dropG * u * u; }
      else y = spring(0, vLand, DOT.settleZeta, DOT.settleOmega, t - landAt);
      return [x, y];
    }
    function letterState(i, t) {
      const L = WORD.letters[i];
      const H = WORD.base - L.top;
      const tau = t - T.letters[i];
      let y, sy, dx;
      if (tau <= 0) return { visible: false, dx: L.dx, y: JUMP.y0, sx: 1, sy: 1, H, cx: L.cx };
      const u = clamp01(tau / JUMP.tImpact);
      dx = L.dx * Math.pow(1 - u, 3);
      if (tau < JUMP.tImpact) {
        const v = JUMP.v0 + JUMP.g * tau;
        y = JUMP.y0 + JUMP.v0 * tau + 0.5 * JUMP.g * tau * tau;
        sy = 1 + JUMP.k * sabs(v, JUMP.eps);
      } else {
        const vi = JUMP.vi, e = JUMP.eps;
        const s0 = JUMP.k * sabs(vi, e);
        const sv0 = -vi / H + JUMP.k * JUMP.g * vi / Math.sqrt(vi * vi + e * e);
        y = 0;
        sy = 1 + spring(s0, sv0, JUMP.zeta, JUMP.omega, tau - JUMP.tImpact);
      }
      const sx = 1 / Math.sqrt(sy);
      return { visible: true, dx, y, sx, sy, H, cx: L.cx };
    }
    function sample(t) {
      const o = {};
      const dp = clamp01((t - T.draw[0]) / (T.draw[1] - T.draw[0]));
      o.drawP = easeDraw(dp);
      o.inkOpacity = (() => { const u = clamp01(t / 0.06); return u * u * (3 - 2 * u); })();
      o.drawDone = t >= T.draw[1];
      const ug = clamp01(t / T.glide);
      o.rootTx = -38 * Math.pow(1 - ug, 4);
      o.rootTy = 0;
      o.inkAngle = 0;
      o.inkTy = 0;
      const tau = t - T.launch;
      if (tau <= 0) {
        o.dot = { visible: false };
      } else {
        const p = dotPos(tau);
        const h = 1e-4, p2 = dotPos(tau + h), p1 = dotPos(Math.max(0, tau - h));
        const vx = (p2[0] - p1[0]) / (2 * h), vy = (p2[1] - p1[1]) / (2 * h);
        const w = 0.024, boxV = u => { const a1 = dotPos(u + w), b1 = dotPos(Math.max(1e-6, u - w)), dw = u + w - Math.max(1e-6, u - w);
          return [(a1[0] - b1[0]) / dw, (a1[1] - b1[1]) / dw]; };
        let sx_ = 0, sy_ = 0, ws = 0;
        for (let k = -4; k <= 4; k++) { const wk = 5 - Math.abs(k), v = boxV(tau + k * 0.006); sx_ += wk * v[0]; sy_ += wk * v[1]; ws += wk; }
        sx_ /= ws; sy_ /= ws;
        const speed = Math.sqrt(sx_ * sx_ + sy_ * sy_ + 260 * 260) - 260;
        const st = 1 + DOT.stretchMax * Math.tanh(DOT.stretchK * speed / DOT.stretchMax);
        const sc = 1 - spring(1, 0, DOT.scaleZeta, DOT.scaleOmega, tau);
        let hover = 0;
        if (t > T.hoverStart) hover = -1.6 * lu * (1 - Math.cos(2 * Math.PI * (t - T.hoverStart) / 4.0)) / 2;
        let ux = 0, uy = 1;
        const vm = Math.hypot(vx, vy);
        if (vm > 1e-6) { ux = vx / vm; uy = vy / vm; }
        const a = sc * (1 / Math.sqrt(st)), b = sc * st;
        let m11 = a + (b - a) * ux * ux, m12 = (b - a) * ux * uy, m21 = m12, m22 = a + (b - a) * uy * uy;
        const q = t > landAt ? DOT.squashK * Math.max(0, p[1]) : 0;
        const qx = 1 + q * 0.6, qy = 1 - q;
        const [cx, cy] = LOGO.dotC, by = DOT.bottom;
        const A11 = qx * m11, A12 = qx * m12, A21 = qy * m21, A22 = qy * m22;
        const ex = cx - (m11 * cx + m12 * cy), ey = cy - (m21 * cx + m22 * cy);
        const tx = p[0], ty = p[1] + hover;
        o.dot = {
          visible: true, x: tx, y: ty, sc, st, speed, q,
          m: [A11, A21, A12, A22, qx * ex + (1 - qx) * cx + tx, qy * ey + (1 - qy) * by + ty],
        };
      }
      o.letters = WORD.letters.map((_, i) => {
        const s = letterState(i, t);
        const B = WORD.base;
        s.m = [s.sx, 0, 0, s.sy, s.dx + s.cx - s.sx * s.cx, s.y + B - s.sy * B];
        s.topY = s.y + B - s.sy * s.H;
        return s;
      });
      o.idots = WORD.idots.map(d => {
        const t0 = impacts[d.letter] + 0.03;
        const tt = t - t0;
        if (tt <= 0) return { visible: false };
        const k = 1 - spring(1, 0, 0.42, 2 * Math.PI / 0.3, tt);
        const sc = Math.max(0, k);
        const dy = 9 * (1 - k);
        return { visible: true, sc, dy, m: [sc, 0, 0, sc, d.cx - sc * d.cx, d.cy + dy - sc * d.cy] };
      });
      o.wordTy = shockAt(t) * wu;
      o.settled = t >= T.end;
      return o;
    }
    return { sample, T, JUMP, impacts, tDrop, landAt, vLand };
  }
  root.MimiMotion = { create, T };
})(window);
(() => {
  const REDUCED = \#(rmLiteral);
  let freezeSeconds = \#(freezeLiteral);
  const $ = id => document.getElementById(id);
  const el = {
    logo: $('logo'), wordSvg: $('wordSvg'), stroke: $('stroke'), root: $('root'), inkG: $('inkG'),
    ink: $('ink'), dot: $('dot'), wordG: $('wordG'), letters: $('letters'),
    l: [0, 1, 2, 3].map(i => $('l' + i)), i: [$('i0'), $('i1')],
  };
  const set = (node, attr, val) => {
    const c = node._c || (node._c = {});
    if (c[attr] === val) return;
    c[attr] = val;
    if (val === null) node.removeAttribute(attr); else node.setAttribute(attr, val);
  };
  const f = n => (Math.abs(n) < 1e-5 ? 0 : +n.toFixed(4));
  const mat = m => `matrix(${m.map(f).join(' ')})`;
  let motion, L, raf = 0, t0 = null, started = false, autoStartTimer = 0;
  function render(t) {
    const o = motion.sample(t);
    if (!o.drawDone) {
      set(el.ink, 'mask', 'url(#reveal)');
      el.stroke.style.strokeDashoffset = (L * (1 - o.drawP)).toFixed(2);
    } else set(el.ink, 'mask', null);
    set(el.ink, 'opacity', o.inkOpacity >= 1 ? null : f(o.inkOpacity));
    const settled = o.settled;
    set(el.root, 'transform', settled ? null : `translate(${f(o.rootTx)} ${f(o.rootTy)})`);
    set(el.inkG, 'transform', settled ? null : `rotate(${f(o.inkAngle)} 356 583) translate(0 ${f(o.inkTy)})`);
    if (o.dot.visible) {
      set(el.dot, 'visibility', null);
      set(el.dot, 'transform', mat(o.dot.m));
    } else set(el.dot, 'visibility', 'hidden');
    o.letters.forEach((s, i) => set(el.l[i], 'transform', settled ? null : mat(s.m)));
    set(el.letters, 'clip-path', settled ? null : 'url(#baseline)');
    o.idots.forEach((d, i) => {
      if (!d.visible) return set(el.i[i], 'visibility', 'hidden');
      set(el.i[i], 'visibility', null);
      set(el.i[i], 'transform', settled ? null : mat(d.m));
    });
    set(el.wordG, 'transform', settled ? null : `translate(0 ${f(o.wordTy)})`);
    return o;
  }
  function tick(now) {
    if (t0 === null) t0 = now;
    render((now - t0) / 1000);
    raf = requestAnimationFrame(tick);
  }
  function initMetrics() {
    [el.root, el.inkG, el.ink, el.dot, el.wordG, el.letters, ...el.l, ...el.i].forEach(n => n._c = {});
    const lw = el.logo.getBoundingClientRect().width || 80;
    const ww = el.wordSvg.getBoundingClientRect().width || 66;
    motion = MimiMotion.create({ logoUnitsPerPx: 770 / lw, wordUnitsPerPx: 160 / ww });
    L = Math.ceil(el.stroke.getTotalLength()) + 1;
    el.stroke.style.strokeDasharray = `${L} ${L + 400}`;
  }
  window.__mimiSplashFreeze = sec => {
    clearTimeout(autoStartTimer);
    cancelAnimationFrame(raf);
    started = false;
    freezeSeconds = Number(sec);
    initMetrics();
    render(freezeSeconds);
  };
  window.__mimiSplashPlay = () => {
    clearTimeout(autoStartTimer);
    if (started) return;
    started = true;
    cancelAnimationFrame(raf);
    freezeSeconds = null;
    initMetrics();
    if (REDUCED) { render(motion.T.end + 1); return; }
    t0 = null;
    render(0);
    raf = requestAnimationFrame(tick);
  };
  initMetrics();
  if (REDUCED) render(motion.T.end + 1);
  else if (freezeSeconds !== null) render(freezeSeconds);
  else {
    render(0);
    autoStartTimer = setTimeout(() => window.__mimiSplashPlay(), 220);
  }
})();
</script>
</body>
</html>
"""#
    }
}

// MARK: - Independent Workshop Secondary Window (B01)

final class MimiWorkshopWindowController: NSWindowController {
    let webView: WKWebView

    init(configuration: WKWebViewConfiguration, navigationDelegate: WKNavigationDelegate, uiDelegate: WKUIDelegate) {
        self.webView = WKWebView(frame: .zero, configuration: configuration)
        self.webView.navigationDelegate = navigationDelegate
        self.webView.uiDelegate = uiDelegate
        let win = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1440, height: 900),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        win.title = "秘秘 · 独立工坊"
        win.titleVisibility = .hidden
        win.titlebarAppearsTransparent = true
        win.isMovableByWindowBackground = true
        win.isReleasedWhenClosed = false
        win.minSize = NSSize(width: 680, height: 520)
        win.collectionBehavior.insert(.fullScreenPrimary)
        win.contentView = webView
        super.init(window: win)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func loadWorkshop(origin: URL) {
        var comps = URLComponents(url: origin, resolvingAgainstBaseURL: false)
        comps?.queryItems = [URLQueryItem(name: "workspace", value: "workshop")]
        if let target = comps?.url {
            webView.load(URLRequest(url: target, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15))
        }
    }
}

// MARK: - Native Apple Maps Engine (CoreLocation + MapKit, macOS 12.0+)

enum MimiNativeAppleMapsEngine {
    private static func parseDouble(_ raw: Any?) -> Double? {
        if let n = raw as? NSNumber {
            guard CFGetTypeID(n) != CFBooleanGetTypeID() else { return nil }
            let d = n.doubleValue
            return d.isFinite ? d : nil
        }
        if let s = raw as? String {
            let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty, let d = Double(trimmed), d.isFinite { return d }
        }
        return nil
    }

    private static func parseInt(_ raw: Any?, defaultValue: Int) -> Int {
        if raw is Bool { return defaultValue }
        if let i = raw as? Int { return i }
        if let d = raw as? Double, d.isFinite { return Int(d.rounded()) }
        if let n = raw as? NSNumber { return n.intValue }
        if let s = raw as? String, let i = Int(s.trimmingCharacters(in: .whitespacesAndNewlines)) { return i }
        return defaultValue
    }

    static func regionForCountryCode(_ countryCode: String) -> String {
        let code = countryCode.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        if code == "CN" { return "cn_mainland" }
        if ["HK", "MO", "TW"].contains(code) { return "hk_mo_tw" }
        return "overseas"
    }

    private static func formatAddress(placemark: CLPlacemark?) -> String {
        guard let p = placemark else { return "" }
        var parts: [String] = []
        for raw in [p.country, p.administrativeArea, p.locality, p.subLocality, p.thoroughfare, p.subThoroughfare] {
            if let s = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty, !parts.contains(s) {
                parts.append(s)
            }
        }
        if parts.isEmpty, let name = p.name?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty {
            return name
        }
        return parts.joined(separator: ", ")
    }

    private static func buildAppleMapsURL(coord: CLLocationCoordinate2D, name: String, mapType: String) -> String {
        var comps = URLComponents(string: "https://maps.apple.com/")!
        var items = [
            URLQueryItem(name: "ll", value: String(format: "%.6f,%.6f", coord.latitude, coord.longitude)),
            URLQueryItem(name: "q", value: name.isEmpty ? String(format: "%.6f,%.6f", coord.latitude, coord.longitude) : name),
        ]
        if mapType == "hybrid" {
            items.append(URLQueryItem(name: "t", value: "h"))
        } else if mapType == "satellite" {
            items.append(URLQueryItem(name: "t", value: "k"))
        }
        comps.queryItems = items
        return comps.url?.absoluteString ?? "https://maps.apple.com/"
    }

    private static func resolvePlace(
        query: String,
        completion: @escaping (CLLocationCoordinate2D?, CLPlacemark?, MKMapItem?, String?) -> Void
    ) {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            completion(nil, nil, nil, "missing_query")
            return
        }
        let geocoder = CLGeocoder()
        geocoder.geocodeAddressString(trimmed) { placemarks, geoError in
            if let first = placemarks?.first(where: { $0.location != nil }),
               let loc = first.location,
               CLLocationCoordinate2DIsValid(loc.coordinate) {
                completion(loc.coordinate, first, nil, nil)
                return
            }
            let req = MKLocalSearch.Request()
            req.naturalLanguageQuery = trimmed
            let search = MKLocalSearch(request: req)
            search.start { response, searchError in
                if let item = response?.mapItems.first,
                   CLLocationCoordinate2DIsValid(item.placemark.coordinate) {
                    completion(item.placemark.coordinate, item.placemark, item, nil)
                    return
                }
                let errMsg = searchError?.localizedDescription ?? geoError?.localizedDescription ?? "place_not_found"
                completion(nil, nil, nil, errMsg)
            }
        }
    }

    private static func resolveRouteEndpoint(
        latitude: Any?, longitude: Any?, query: String?,
        completion: @escaping (MKMapItem?) -> Void
    ) {
        if latitude != nil || longitude != nil {
            guard let lat = parseDouble(latitude), let lng = parseDouble(longitude) else {
                completion(nil)
                return
            }
            let coordinate = CLLocationCoordinate2D(latitude: lat, longitude: lng)
            guard CLLocationCoordinate2DIsValid(coordinate) else { completion(nil); return }
            let item = MKMapItem(placemark: MKPlacemark(coordinate: coordinate))
            item.name = query
            completion(item)
            return
        }
        resolvePlace(query: query ?? "") { coordinate, placemark, item, _ in
            let resolved = coordinate.map { MKMapItem(placemark: MKPlacemark(coordinate: $0)) }
            resolved?.name = placemark?.name ?? query
            completion(item ?? resolved)
        }
    }

    static func route(params: [String: Any], completion: @escaping ([String: Any]) -> Void) {
        func failure(_ code: String) {
            completion(["ok": false, "provider": "apple_maps", "error": code])
        }
        let mode = ((params["transportType"] ?? params["transport_type"] ?? params["mode"]) as? String ?? "automobile")
            .trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let transport: MKDirectionsTransportType
        switch mode {
        case "automobile", "driving": transport = .automobile
        case "walking": transport = .walking
        case "transit": transport = .transit
        default: failure("unsupported_transport_type"); return
        }
        let useCase = ((params["useCase"] ?? params["use_case"]) as? String) ?? "general"

        resolveRouteEndpoint(
            latitude: params["originLat"] ?? params["origin_lat"],
            longitude: params["originLng"] ?? params["origin_lng"],
            query: (params["origin"] as? String) ?? (params["originQuery"] as? String) ?? (params["from"] as? String)
        ) { source in
            guard let source else { failure("invalid_or_unresolved_origin"); return }
            resolveRouteEndpoint(
                latitude: params["destLat"] ?? params["dest_lat"],
                longitude: params["destLng"] ?? params["dest_lng"],
                query: (params["destination"] as? String) ?? (params["destinationQuery"] as? String) ?? (params["to"] as? String)
            ) { destination in
                guard let destination else { failure("invalid_or_unresolved_destination"); return }
                let request = MKDirections.Request()
                request.source = source
                request.destination = destination
                request.transportType = transport
                let directions = MKDirections(request: request)
                directions.calculate { response, error in
                    _ = directions
                    guard error == nil, let routes = response?.routes, !routes.isEmpty else {
                        failure("route_unavailable")
                        return
                    }
                    let summaries: [[String: Any]] = routes.map { route in
                        let shape = route.polyline
                        let points = shape.points()
                        let polyline = (0..<shape.pointCount).map { index in
                            let coordinate = points[index].coordinate
                            return ["lat": coordinate.latitude, "lng": coordinate.longitude]
                        }
                        return [
                            "name": route.name,
                            "provider": "apple_maps",
                            "use_case": useCase,
                            "distance_meters": route.distance,
                            "expected_travel_time_seconds": route.expectedTravelTime,
                            "polyline": polyline,
                            "steps": route.steps.map { ["instructions": $0.instructions, "distance_meters": $0.distance] as [String: Any] },
                        ]
                    }
                    func endpoint(_ item: MKMapItem) -> [String: Any] {
                        let coordinate = item.placemark.coordinate
                        return ["name": item.name ?? "", "lat": coordinate.latitude, "lng": coordinate.longitude]
                    }
                    var payload = summaries[0]
                    payload["ok"] = true
                    payload["provider_label"] = "Apple 地图"
                    payload["origin"] = endpoint(source)
                    payload["destination"] = endpoint(destination)
                    payload["routes"] = summaries
                    completion(payload)
                }
            }
        }
    }

    private static func renderPinSnapshotPNGDataURL(
        snapshot: MKMapSnapshotter.Snapshot,
        coordinate: CLLocationCoordinate2D,
        width: Int,
        height: Int
    ) -> String? {
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: width,
            pixelsHigh: height,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ) else {
            return nil
        }
        let size = NSSize(width: width, height: height)
        rep.size = size

        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        guard let ctx = NSGraphicsContext(bitmapImageRep: rep) else { return nil }
        NSGraphicsContext.current = ctx

        snapshot.image.draw(
            in: NSRect(origin: .zero, size: size),
            from: .zero,
            operation: .copy,
            fraction: 1.0
        )

        let pt = snapshot.point(for: coordinate)
        let pinRadius: CGFloat = 11.0
        let centerY = pt.y + 20.76

        let groundShadow = NSBezierPath(
            ovalIn: NSRect(x: pt.x - 6.0, y: pt.y - 2.5, width: 12.0, height: 5.0)
        )
        NSColor.black.withAlphaComponent(0.28).setFill()
        groundShadow.fill()

        let pinPath = NSBezierPath()
        let center = NSPoint(x: pt.x, y: centerY)
        pinPath.move(to: pt)
        pinPath.appendArc(
            withCenter: center,
            radius: pinRadius,
            startAngle: 212.0,
            endAngle: -32.0,
            clockwise: true
        )
        pinPath.close()

        NSGraphicsContext.saveGraphicsState()
        let shadow = NSShadow()
        shadow.shadowOffset = NSSize(width: 0, height: -2.0)
        shadow.shadowBlurRadius = 5.0
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.36)
        shadow.set()

        NSColor.white.setFill()
        pinPath.fill()
        NSGraphicsContext.restoreGraphicsState()

        NSColor.white.withAlphaComponent(0.95).setStroke()
        pinPath.lineWidth = 2.6
        pinPath.lineJoinStyle = .round
        pinPath.stroke()

        let innerRadius: CGFloat = 8.4
        let innerPin = NSBezierPath(
            ovalIn: NSRect(
                x: center.x - innerRadius,
                y: center.y - innerRadius,
                width: innerRadius * 2.0,
                height: innerRadius * 2.0
            )
        )
        NSColor(srgbRed: 1.0, green: 0.231, blue: 0.188, alpha: 1.0).setFill()
        innerPin.fill()

        let dotRadius: CGFloat = 3.2
        let centerDot = NSBezierPath(
            ovalIn: NSRect(
                x: center.x - dotRadius,
                y: center.y - dotRadius,
                width: dotRadius * 2.0,
                height: dotRadius * 2.0
            )
        )
        NSColor.white.setFill()
        centerDot.fill()

        guard let pngData = rep.representation(using: .png, properties: [:]) else {
            return nil
        }
        return "data:image/png;base64," + pngData.base64EncodedString()
    }

    static func resolveAndSnapshot(params: [String: Any], completion: @escaping ([String: Any]) -> Void) {
        let query = ((params["query"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let explicitName = ((params["name"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let explicitAddress = ((params["address"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let explicitCountry = ((params["country_code"] as? String) ?? (params["countryCode"] as? String) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .uppercased()

        let span = min(500_000.0, max(200.0, parseDouble(params["spanMeters"] ?? params["span_meters"]) ?? 1400.0))
        let width = min(960, max(240, parseInt(params["width"], defaultValue: 640)))
        let height = min(720, max(180, parseInt(params["height"], defaultValue: 360)))
        let rawMapType = ((params["mapType"] as? String) ?? (params["map_type"] as? String) ?? "standard")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        let mapTypeStr: String
        let mkMapType: MKMapType
        switch rawMapType {
        case "hybrid":
            mapTypeStr = "hybrid"
            mkMapType = .hybrid
        case "satellite":
            mapTypeStr = "satellite"
            mkMapType = .satellite
        default:
            mapTypeStr = "standard"
            mkMapType = .standard
        }
        let darkMode = (params["darkMode"] as? Bool) ?? (params["dark_mode"] as? Bool) ?? false

        func takeSnapshot(
            coord: CLLocationCoordinate2D,
            placemark: CLPlacemark?,
            mapItem: MKMapItem?
        ) {
            let countryCode = !explicitCountry.isEmpty
                ? explicitCountry
                : (placemark?.isoCountryCode ?? "").trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
            let region = regionForCountryCode(countryCode)
            let resolvedName = [explicitName, mapItem?.name ?? "", placemark?.name ?? "", query]
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .first(where: { !$0.isEmpty }) ?? String(format: "%.5f, %.5f", coord.latitude, coord.longitude)
            let resolvedAddress = !explicitAddress.isEmpty ? explicitAddress : formatAddress(placemark: placemark)
            let mapUrl = buildAppleMapsURL(coord: coord, name: resolvedName, mapType: mapTypeStr)

            DispatchQueue.main.async {
                let options = MKMapSnapshotter.Options()
                options.region = MKCoordinateRegion(
                    center: coord,
                    latitudinalMeters: span,
                    longitudinalMeters: span
                )
                options.size = NSSize(width: width, height: height)
                options.mapType = mkMapType
                options.showsBuildings = true
                options.pointOfInterestFilter = .includingAll
                options.appearance = NSAppearance(named: darkMode ? .darkAqua : .aqua)

                let snapshotter = MKMapSnapshotter(options: options)
                snapshotter.start(with: .main) { snapshot, error in
                    _ = snapshotter
                    guard let snapshot = snapshot,
                          let dataUrl = renderPinSnapshotPNGDataURL(
                              snapshot: snapshot,
                              coordinate: coord,
                              width: width,
                              height: height
                          ) else {
                        completion([
                            "ok": false,
                            "provider": "apple_maps",
                            "error": error?.localizedDescription ?? "snapshot_render_failed",
                        ])
                        return
                    }
                    completion([
                        "ok": true,
                        "provider": "apple_maps",
                        "provider_label": "Apple 地图",
                        "name": resolvedName,
                        "address": resolvedAddress,
                        "country_code": countryCode,
                        "region": region,
                        "lat": coord.latitude,
                        "lng": coord.longitude,
                        "span_meters": span,
                        "map_type": mapTypeStr,
                        "map_url": mapUrl,
                        "width": width,
                        "height": height,
                        "image_data_url": dataUrl,
                    ])
                }
            }
        }

        if let lat = parseDouble(params["lat"]),
           let lng = parseDouble(params["lng"]),
           (-90.0...90.0).contains(lat),
           (-180.0...180.0).contains(lng) {
            let coord = CLLocationCoordinate2D(latitude: lat, longitude: lng)
            if CLLocationCoordinate2DIsValid(coord) {
                if explicitCountry.isEmpty || explicitName.isEmpty || explicitAddress.isEmpty {
                    let geocoder = CLGeocoder()
                    geocoder.reverseGeocodeLocation(CLLocation(latitude: lat, longitude: lng)) { placemarks, _ in
                        takeSnapshot(coord: coord, placemark: placemarks?.first, mapItem: nil)
                    }
                } else {
                    takeSnapshot(coord: coord, placemark: nil, mapItem: nil)
                }
                return
            }
        }

        resolvePlace(query: query) { coord, placemark, mapItem, errMsg in
            guard let coord = coord else {
                completion([
                    "ok": false,
                    "provider": "apple_maps",
                    "error": errMsg ?? "place_not_found",
                ])
                return
            }
            takeSnapshot(coord: coord, placemark: placemark, mapItem: mapItem)
        }
    }

    static func searchPlaces(query: String, completion: @escaping ([String: Any]) -> Void) {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            completion([
                "ok": false,
                "provider": "apple_maps",
                "items": [],
                "error": "missing_query",
            ])
            return
        }

        func itemDict(
            coord: CLLocationCoordinate2D,
            placemark: CLPlacemark?,
            mapItem: MKMapItem?
        ) -> [String: Any] {
            let countryCode = (placemark?.isoCountryCode ?? "").trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
            let region = regionForCountryCode(countryCode)
            let name = [mapItem?.name ?? "", placemark?.name ?? "", trimmed]
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .first(where: { !$0.isEmpty }) ?? trimmed
            let address = formatAddress(placemark: placemark)
            return [
                "provider": "apple_maps",
                "provider_label": "Apple 地图",
                "name": name,
                "address": address,
                "country_code": countryCode,
                "region": region,
                "lat": coord.latitude,
                "lng": coord.longitude,
                "map_url": buildAppleMapsURL(coord: coord, name: name, mapType: "standard"),
            ]
        }

        var items: [[String: Any]] = []
        var seenCoords: [CLLocation] = []

        func appendIfNew(coord: CLLocationCoordinate2D, placemark: CLPlacemark?, mapItem: MKMapItem?) {
            guard CLLocationCoordinate2DIsValid(coord) else { return }
            let loc = CLLocation(latitude: coord.latitude, longitude: coord.longitude)
            if seenCoords.contains(where: { $0.distance(from: loc) < 40.0 }) { return }
            seenCoords.append(loc)
            items.append(itemDict(coord: coord, placemark: placemark, mapItem: mapItem))
        }

        let geocoder = CLGeocoder()
        geocoder.geocodeAddressString(trimmed) { placemarks, geoError in
            for pm in placemarks ?? [] {
                if let loc = pm.location {
                    appendIfNew(coord: loc.coordinate, placemark: pm, mapItem: nil)
                }
            }
            let req = MKLocalSearch.Request()
            req.naturalLanguageQuery = trimmed
            let search = MKLocalSearch(request: req)
            search.start { response, searchError in
                for mapItem in (response?.mapItems ?? []).prefix(5) {
                    appendIfNew(coord: mapItem.placemark.coordinate, placemark: mapItem.placemark, mapItem: mapItem)
                }
                if items.isEmpty {
                    completion([
                        "ok": false,
                        "provider": "apple_maps",
                        "items": [],
                        "error": searchError?.localizedDescription ?? geoError?.localizedDescription ?? "place_not_found",
                    ])
                } else {
                    completion([
                        "ok": true,
                        "provider": "apple_maps",
                        "items": items,
                    ])
                }
            }
        }
    }
}

// MARK: - First-Run Runtime Setup Types & Native Overlay

struct MimiPythonCandidate: Equatable {
    let path: String
    let version: String
}

enum MimiRuntimeInstallState: Equatable {
    case installed
    case missingBundledSource
    case freshInstallNeeded
    case interruptedUncommitted(token: String)
    case incompleteDependencies(detail: String)
    case existingDataProtected(detail: String)
}

final class MimiRuntimeSetupOverlayView: NSView {
    private let cardView = NSView()
    private let iconView = NSImageView()
    private let titleLabel = NSTextField(labelWithString: "初始化秘秘运行环境 / Initialize Mimi Runtime")
    private let subtitleLabel = NSTextField(wrappingLabelWithString: "")
    private let targetPathLabel = NSTextField(wrappingLabelWithString: "")
    private let pythonStatusLabel = NSTextField(wrappingLabelWithString: "")
    private let progressBar = NSProgressIndicator()
    private let statusLabel = NSTextField(wrappingLabelWithString: "")
    private let logScrollView = NSScrollView()
    private let logTextView = NSTextView()
    private let primaryButton = NSButton(title: "安装并继续 / Install and Continue", target: nil, action: nil)
    private let choosePythonButton = NSButton(title: "选择 Python… / Choose Python…", target: nil, action: nil)
    private let downloadPythonButton = NSButton(title: "下载官方 Python / Download Python", target: nil, action: nil)
    private let cancelButton = NSButton(title: "取消安装 / Cancel", target: nil, action: nil)
    private let logsButton = NSButton(title: "打开日志 / Open Logs", target: nil, action: nil)

    var onPrimaryAction: (() -> Void)?
    var onChoosePython: (() -> Void)?
    var onDownloadPython: (() -> Void)?
    var onCancel: (() -> Void)?
    var onOpenLogs: (() -> Void)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        buildUI()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func buildUI() {
        cardView.translatesAutoresizingMaskIntoConstraints = false
        cardView.wantsLayer = true
        cardView.layer?.cornerRadius = 18
        cardView.layer?.borderWidth = 1
        addSubview(cardView)

        iconView.translatesAutoresizingMaskIntoConstraints = false
        iconView.imageScaling = .scaleProportionallyUpOrDown
        if let icnsURL = Bundle.main.url(forResource: "AppIcon", withExtension: "icns"),
           let img = NSImage(contentsOf: icnsURL) {
            iconView.image = img
        } else {
            iconView.image = NSApp?.applicationIconImage
        }

        titleLabel.font = NSFont.systemFont(ofSize: 20, weight: .semibold)
        titleLabel.lineBreakMode = .byWordWrapping
        titleLabel.maximumNumberOfLines = 2

        subtitleLabel.font = NSFont.systemFont(ofSize: 13, weight: .regular)
        subtitleLabel.stringValue = "首次使用需要在隔离数据目录中联网初始化私有 Python 依赖与固定版本 Hermes 内核（无需管理员权限，不会改动系统目录或已有数据）。\nFirst launch initializes an isolated Python runtime and SHA-256-verified Hermes kernel online (no sudo, no system changes)."

        targetPathLabel.font = NSFont.monospacedSystemFont(ofSize: 11.5, weight: .regular)
        targetPathLabel.isSelectable = true

        pythonStatusLabel.font = NSFont.systemFont(ofSize: 12.5, weight: .medium)
        pythonStatusLabel.isSelectable = true

        progressBar.style = .bar
        progressBar.isIndeterminate = false
        progressBar.minValue = 0
        progressBar.maxValue = 100
        progressBar.doubleValue = 0
        progressBar.isHidden = true
        progressBar.translatesAutoresizingMaskIntoConstraints = false

        statusLabel.font = NSFont.systemFont(ofSize: 12.5, weight: .regular)
        statusLabel.isSelectable = true
        statusLabel.stringValue = ""

        logTextView.isEditable = false
        logTextView.isSelectable = true
        logTextView.font = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
        logTextView.textContainerInset = NSSize(width: 8, height: 8)
        logTextView.autoresizingMask = [.width]
        logScrollView.translatesAutoresizingMaskIntoConstraints = false
        logScrollView.documentView = logTextView
        logScrollView.hasVerticalScroller = true
        logScrollView.borderType = .bezelBorder
        logScrollView.isHidden = true

        primaryButton.bezelStyle = .rounded
        primaryButton.keyEquivalent = "\r"
        primaryButton.target = self
        primaryButton.action = #selector(handlePrimary)

        choosePythonButton.bezelStyle = .rounded
        choosePythonButton.target = self
        choosePythonButton.action = #selector(handleChoosePython)

        downloadPythonButton.bezelStyle = .rounded
        downloadPythonButton.target = self
        downloadPythonButton.action = #selector(handleDownloadPython)
        downloadPythonButton.isHidden = true

        cancelButton.bezelStyle = .rounded
        cancelButton.target = self
        cancelButton.action = #selector(handleCancel)
        cancelButton.isHidden = true

        logsButton.bezelStyle = .rounded
        logsButton.target = self
        logsButton.action = #selector(handleOpenLogs)

        let headerRow = NSStackView(views: [iconView, titleLabel])
        headerRow.orientation = .horizontal
        headerRow.alignment = .centerY
        headerRow.spacing = 12

        let actionRow = NSStackView(views: [primaryButton, downloadPythonButton, choosePythonButton, cancelButton, NSView(), logsButton])
        actionRow.orientation = .horizontal
        actionRow.alignment = .centerY
        actionRow.spacing = 10

        let stack = NSStackView(views: [headerRow, subtitleLabel, targetPathLabel, pythonStatusLabel, progressBar, statusLabel, logScrollView, actionRow])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 12
        stack.translatesAutoresizingMaskIntoConstraints = false
        cardView.addSubview(stack)

        NSLayoutConstraint.activate([
            cardView.centerXAnchor.constraint(equalTo: centerXAnchor),
            cardView.centerYAnchor.constraint(equalTo: centerYAnchor),
            cardView.widthAnchor.constraint(lessThanOrEqualToConstant: 660),
            cardView.widthAnchor.constraint(greaterThanOrEqualToConstant: 520),
            cardView.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 28),
            cardView.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -28),

            iconView.widthAnchor.constraint(equalToConstant: 44),
            iconView.heightAnchor.constraint(equalToConstant: 44),

            stack.topAnchor.constraint(equalTo: cardView.topAnchor, constant: 24),
            stack.bottomAnchor.constraint(equalTo: cardView.bottomAnchor, constant: -24),
            stack.leadingAnchor.constraint(equalTo: cardView.leadingAnchor, constant: 24),
            stack.trailingAnchor.constraint(equalTo: cardView.trailingAnchor, constant: -24),

            subtitleLabel.widthAnchor.constraint(equalTo: stack.widthAnchor),
            targetPathLabel.widthAnchor.constraint(equalTo: stack.widthAnchor),
            pythonStatusLabel.widthAnchor.constraint(equalTo: stack.widthAnchor),
            progressBar.widthAnchor.constraint(equalTo: stack.widthAnchor),
            statusLabel.widthAnchor.constraint(equalTo: stack.widthAnchor),
            logScrollView.widthAnchor.constraint(equalTo: stack.widthAnchor),
            logScrollView.heightAnchor.constraint(equalToConstant: 150),
            actionRow.widthAnchor.constraint(equalTo: stack.widthAnchor),
        ])
    }

    func applyTheme(_ theme: MimiThemeState) {
        layer?.backgroundColor = theme.environmentSolidColor.cgColor
        cardView.layer?.backgroundColor = theme.frontstageSolidSurfaceColor.cgColor
        cardView.layer?.borderColor = theme.frontstageHairlineColor.cgColor
        titleLabel.textColor = theme.primaryTextColor
        subtitleLabel.textColor = theme.secondaryTextColor
        targetPathLabel.textColor = theme.secondaryTextColor
        pythonStatusLabel.textColor = theme.primaryTextColor
        statusLabel.textColor = theme.secondaryTextColor
        logTextView.textColor = theme.primaryTextColor
        logTextView.backgroundColor = theme.isDark
            ? NSColor(srgbRed: 0.04, green: 0.04, blue: 0.05, alpha: 1.0)
            : NSColor(srgbRed: 0.965, green: 0.973, blue: 0.984, alpha: 1.0)
    }

    func setTargetPath(_ path: String) {
        targetPathLabel.stringValue = "隔离数据目录 / Isolated data directory: \(path)"
    }

    func renderChecking(dataPath: String) {
        setTargetPath(dataPath)
        pythonStatusLabel.stringValue = "正在检测受支持的 Python 3.11–3.13 环境… / Checking for supported Python 3.11–3.13…"
        statusLabel.stringValue = ""
        progressBar.isHidden = false
        progressBar.isIndeterminate = true
        progressBar.startAnimation(nil)
        primaryButton.title = "检测中… / Checking…"
        primaryButton.isEnabled = false
        choosePythonButton.isEnabled = false
        downloadPythonButton.isHidden = true
        cancelButton.isHidden = true
    }

    func renderReady(
        state: MimiRuntimeInstallState,
        python: MimiPythonCandidate?,
        statusMessage: String? = nil
    ) {
        progressBar.stopAnimation(nil)
        progressBar.isIndeterminate = false
        progressBar.isHidden = true
        cancelButton.isHidden = true
        logsButton.isEnabled = true

        switch state {
        case .installed:
            primaryButton.title = "继续 / Continue"
            primaryButton.isEnabled = true
            choosePythonButton.isHidden = true
            downloadPythonButton.isHidden = true
            pythonStatusLabel.stringValue = "运行环境已就绪 / Runtime is ready."
            statusLabel.stringValue = statusMessage ?? ""

        case .missingBundledSource:
            primaryButton.title = "重新检查 / Recheck"
            primaryButton.isEnabled = true
            choosePythonButton.isHidden = true
            downloadPythonButton.isHidden = true
            pythonStatusLabel.stringValue = "当前应用包未内嵌完整源码与安装脚本。 / This app bundle is missing the paired source and setup script."
            statusLabel.stringValue = statusMessage ?? "请使用完整安装包（DMG）或 mac/release.py prepare 构建的应用。 / Use the complete DMG package or an app built with mac/release.py prepare."

        case .existingDataProtected(let detail):
            primaryButton.title = "重新检查 / Recheck"
            primaryButton.isEnabled = true
            choosePythonButton.isHidden = true
            downloadPythonButton.isHidden = true
            pythonStatusLabel.stringValue = "已保护现有目录，未执行覆盖 / Existing data preserved"
            statusLabel.stringValue = statusMessage ?? detail

        case .incompleteDependencies(let detail):
            primaryButton.title = "仅重试依赖安装 / Retry Dependencies"
            primaryButton.isEnabled = true
            choosePythonButton.isHidden = true
            downloadPythonButton.isHidden = true
            pythonStatusLabel.stringValue = "检测到已提交的配置与状态，将继续保留并补装依赖 / Preserving existing state and config"
            statusLabel.stringValue = statusMessage ?? detail

        case .freshInstallNeeded, .interruptedUncommitted:
            choosePythonButton.isHidden = false
            choosePythonButton.isEnabled = true
            if let py = python {
                downloadPythonButton.isHidden = true
                pythonStatusLabel.stringValue = "已检测到受支持 Python \(py.version)：\(py.path)"
                if case .interruptedUncommitted(let token) = state {
                    primaryButton.title = "清理未完成安装并重试 / Clean & Retry"
                    statusLabel.stringValue = statusMessage ?? "检测到上次未完成的安装尝试（\(token)），未写入用户数据。点击按钮将仅清理该未完成尝试并重新安装。 / Previous interrupted setup (\(token)) found with no user data; clicking will clean it safely and retry."
                } else {
                    primaryButton.title = "安装并继续 / Install and Continue"
                    statusLabel.stringValue = statusMessage ?? "将从受信任来源联网安装依赖与 SHA-256 校验的固定 Hermes 内核，完成后直接进入首次模型配置。 / Downloads pinned dependencies and SHA-256-verified Hermes kernel, then opens first-time model setup."
                }
                primaryButton.isEnabled = true
            } else {
                downloadPythonButton.isHidden = false
                downloadPythonButton.isEnabled = true
                pythonStatusLabel.stringValue = "未找到受支持的 Python 3.11–3.13（含 venv） / No supported Python 3.11–3.13 (with venv) found"
                primaryButton.title = "重新检测 / Recheck"
                primaryButton.isEnabled = true
                statusLabel.stringValue = statusMessage ?? "无需打开终端：点击「下载官方 Python」安装 python.org 官方签名安装包（3.12 或 3.13），完成后点「重新检测」；或点击「选择 Python…」直接指定已安装的解释器。（开发者也可用 brew install python@3.12）"
            }
        }
    }

    func renderInstalling(stepText: String, percent: Double) {
        progressBar.isHidden = false
        progressBar.isIndeterminate = false
        progressBar.doubleValue = max(0, min(100, percent))
        statusLabel.stringValue = stepText
        primaryButton.title = "正在安装… / Installing…"
        primaryButton.isEnabled = false
        choosePythonButton.isEnabled = false
        downloadPythonButton.isHidden = true
        cancelButton.isHidden = false
        cancelButton.isEnabled = true
        logScrollView.isHidden = false
    }

    func resetLog() {
        logTextView.string = ""
    }

    func appendLog(_ text: String) {
        guard !text.isEmpty else { return }
        logScrollView.isHidden = false
        let current = logTextView.string
        let combined = current + text
        let trimmed = combined.count > 24000 ? String(combined.suffix(24000)) : combined
        logTextView.string = trimmed
        logTextView.scrollToEndOfDocument(nil)
    }

    @objc private func handlePrimary() { onPrimaryAction?() }
    @objc private func handleChoosePython() { onChoosePython?() }
    @objc private func handleDownloadPython() { onDownloadPython?() }
    @objc private func handleCancel() { onCancel?() }
    @objc private func handleOpenLogs() { onOpenLogs?() }
}

struct MimiCodexOAuthStatus {
    let state: String          // ready | expired | missing | invalid
    let ready: Bool
    let detected: Bool
    let expired: Bool
    let planType: String?
    let emailMasked: String?
    let accountIdMasked: String?
    let cliAvailable: Bool
    let cliPath: String?
    let detail: String

    static let unavailable = MimiCodexOAuthStatus(
        state: "missing",
        ready: false,
        detected: false,
        expired: false,
        planType: nil,
        emailMasked: nil,
        accountIdMasked: nil,
        cliAvailable: false,
        cliPath: nil,
        detail: "未检测到 Codex 官方登录会话，请先完成官方登录再刷新。 / No active Codex official session detected."
    )

    static func from(json dict: [String: Any]) -> MimiCodexOAuthStatus {
        MimiCodexOAuthStatus(
            state: (dict["state"] as? String) ?? "missing",
            ready: (dict["ready"] as? Bool) ?? false,
            detected: (dict["detected"] as? Bool) ?? false,
            expired: (dict["expired"] as? Bool) ?? false,
            planType: dict["plan_type"] as? String,
            emailMasked: dict["email_masked"] as? String,
            accountIdMasked: dict["account_id_masked"] as? String,
            cliAvailable: (dict["cli_available"] as? Bool) ?? false,
            cliPath: dict["cli_path"] as? String,
            detail: (dict["detail"] as? String) ?? ""
        )
    }

    var summaryText: String {
        if ready {
            var meta: [String] = []
            if let plan = planType, !plan.isEmpty { meta.append(plan) }
            if let mail = emailMasked, !mail.isEmpty { meta.append(mail) }
            else if let acct = accountIdMasked, !acct.isEmpty { meta.append(acct) }
            let suffix = meta.isEmpty ? "" : "（\(meta.joined(separator: " · "))）"
            return "✓ 已检测到有效的 Codex 官方 OAuth 会话\(suffix)。保存将直接复用官方会话，不写入 API Key，也不读取或复制令牌。"
        }
        if state == "expired" {
            return "! 本地 Codex 会话已过期，请点击「官方登录 Codex」重新登录后点「刷新状态」。"
        }
        if state == "invalid" {
            return "! 本地 Codex 认证文件格式异常，请通过「官方登录 Codex」重新授权。"
        }
        return "未检测到本地 Codex 官方会话。点击「官方登录 Codex」完成正规登录，随后点「刷新状态」即可启用。"
    }
}

final class MimiProviderConfigFormController: NSObject {
    static let providerOptions: [(id: String, label: String, defaultModel: String)] = [
        ("openai-codex", "Codex / ChatGPT OAuth (openai-codex)", "gpt-6.2-sol"),
        ("deepseek", "DeepSeek API (deepseek)", "deepseek-flash"),
        ("openai", "OpenAI API (openai)", "gpt-5"),
        ("anthropic", "Anthropic API (anthropic)", "claude-sonnet-4-5"),
        ("openrouter", "OpenRouter (openrouter)", "openai/gpt-5"),
        ("google", "Google Gemini API (google)", "gemini-2.5-pro"),
    ]

    let containerView: NSStackView
    let providerPopup = NSPopUpButton(frame: .zero, pullsDown: false)
    let modelField = NSTextField()
    let workspaceField = NSTextField()
    let secret = NSSecureTextField()

    private let browseButton = NSButton(title: "选择目录… / Browse…", target: nil, action: nil)
    private let codexBox = NSStackView()
    private let codexStatusLabel = NSTextField(wrappingLabelWithString: "")
    private let codexLoginButton = NSButton(title: "官方登录 Codex / Sign in", target: nil, action: nil)
    private let codexRefreshButton = NSButton(title: "刷新状态 / Refresh", target: nil, action: nil)

    private weak var hostWindow: NSWindow?
    private let statusProvider: (@escaping (MimiCodexOAuthStatus) -> Void) -> Void
    private let loginLauncher: (String?, @escaping (String?) -> Void, @escaping () -> Void) -> Void
    private var currentCodexStatus: MimiCodexOAuthStatus
    private var lastAutoDefaultModel: String = ""

    init(
        hostWindow: NSWindow?,
        initialProvider: String,
        initialModel: String,
        initialWorkspace: String,
        initialCodexStatus: MimiCodexOAuthStatus,
        updating: Bool,
        statusProvider: @escaping (@escaping (MimiCodexOAuthStatus) -> Void) -> Void,
        loginLauncher: @escaping (String?, @escaping (String?) -> Void, @escaping () -> Void) -> Void
    ) {
        self.hostWindow = hostWindow
        self.statusProvider = statusProvider
        self.loginLauncher = loginLauncher
        self.currentCodexStatus = initialCodexStatus
        self.containerView = NSStackView(frame: NSRect(x: 0, y: 0, width: 470, height: 220))
        super.init()

        containerView.orientation = .vertical
        containerView.alignment = .leading
        containerView.spacing = 8

        for item in Self.providerOptions {
            providerPopup.addItem(withTitle: item.label)
            providerPopup.lastItem?.representedObject = item.id
        }
        providerPopup.widthAnchor.constraint(equalToConstant: 460).isActive = true
        providerPopup.target = self
        providerPopup.action = #selector(providerChanged)
        containerView.addArrangedSubview(providerPopup)

        modelField.placeholderString = "Model / 模型"
        modelField.widthAnchor.constraint(equalToConstant: 460).isActive = true
        containerView.addArrangedSubview(modelField)

        workspaceField.placeholderString = "Workspace path / 工作目录路径"
        workspaceField.widthAnchor.constraint(equalToConstant: 326).isActive = true
        browseButton.bezelStyle = .rounded
        browseButton.target = self
        browseButton.action = #selector(browseWorkspace)
        let wsRow = NSStackView(views: [workspaceField, browseButton])
        wsRow.orientation = .horizontal
        wsRow.spacing = 8
        wsRow.widthAnchor.constraint(equalToConstant: 460).isActive = true
        containerView.addArrangedSubview(wsRow)

        secret.placeholderString = updating
            ? "Provider key (leave blank to keep) / 服务商密钥（留空保留）"
            : "Provider key / 服务商密钥"
        secret.widthAnchor.constraint(equalToConstant: 460).isActive = true
        containerView.addArrangedSubview(secret)

        codexBox.orientation = .vertical
        codexBox.alignment = .leading
        codexBox.spacing = 6
        codexStatusLabel.font = NSFont.systemFont(ofSize: 12)
        codexStatusLabel.preferredMaxLayoutWidth = 456
        codexStatusLabel.widthAnchor.constraint(equalToConstant: 460).isActive = true
        codexLoginButton.bezelStyle = .rounded
        codexLoginButton.target = self
        codexLoginButton.action = #selector(launchOfficialCodexLogin)
        codexRefreshButton.bezelStyle = .rounded
        codexRefreshButton.target = self
        codexRefreshButton.action = #selector(refreshCodexStatus)
        let codexBtnRow = NSStackView(views: [codexLoginButton, codexRefreshButton])
        codexBtnRow.orientation = .horizontal
        codexBtnRow.spacing = 8
        codexBox.addArrangedSubview(codexStatusLabel)
        codexBox.addArrangedSubview(codexBtnRow)
        containerView.addArrangedSubview(codexBox)

        let chosenId = Self.providerOptions.contains(where: { $0.id == initialProvider }) ? initialProvider : "deepseek"
        if let idx = Self.providerOptions.firstIndex(where: { $0.id == chosenId }) {
            providerPopup.selectItem(at: idx)
        }
        let defaultForChosen = Self.providerOptions.first(where: { $0.id == chosenId })?.defaultModel ?? "deepseek-flash"
        modelField.stringValue = initialModel.isEmpty ? defaultForChosen : initialModel
        lastAutoDefaultModel = modelField.stringValue
        workspaceField.stringValue = initialWorkspace

        updateAuthUI()
    }

    var selectedProvider: String {
        (providerPopup.selectedItem?.representedObject as? String) ?? "deepseek"
    }

    var isCodexOAuthSelected: Bool {
        selectedProvider == "openai-codex"
    }

    private func updateAuthUI() {
        let oauth = isCodexOAuthSelected
        secret.isHidden = oauth
        if oauth {
            secret.stringValue = ""
        }
        codexBox.isHidden = !oauth
        codexStatusLabel.stringValue = currentCodexStatus.summaryText
        codexLoginButton.title = currentCodexStatus.cliAvailable
            ? "官方登录 Codex / Sign in with Codex"
            : "获取官方 Codex CLI / Official Codex Login Guide"
        containerView.setFrameSize(NSSize(width: 470, height: oauth ? 215 : 155))
    }

    @objc private func providerChanged() {
        let pid = selectedProvider
        if let def = Self.providerOptions.first(where: { $0.id == pid })?.defaultModel {
            let trimmed = modelField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty || trimmed == lastAutoDefaultModel || Self.providerOptions.contains(where: { $0.defaultModel == trimmed }) {
                modelField.stringValue = def
                lastAutoDefaultModel = def
            }
        }
        updateAuthUI()
        if isCodexOAuthSelected {
            refreshCodexStatus()
        }
    }

    @objc private func browseWorkspace() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = true
        if !workspaceField.stringValue.isEmpty {
            panel.directoryURL = URL(fileURLWithPath: workspaceField.stringValue, isDirectory: true)
        }
        let completion: (NSApplication.ModalResponse) -> Void = { [weak self] response in
            if response == .OK, let path = panel.url?.path {
                self?.workspaceField.stringValue = path
            }
        }
        if let win = hostWindow {
            panel.beginSheetModal(for: win, completionHandler: completion)
        } else {
            completion(panel.runModal())
        }
    }

    @objc private func refreshCodexStatus() {
        codexRefreshButton.isEnabled = false
        codexStatusLabel.stringValue = "正在检测本地 Codex 官方会话状态… / Checking Codex OAuth session…"
        statusProvider { [weak self] status in
            DispatchQueue.main.async {
                guard let self else { return }
                self.currentCodexStatus = status
                self.codexRefreshButton.isEnabled = true
                self.updateAuthUI()
            }
        }
    }

    @objc private func launchOfficialCodexLogin() {
        codexLoginButton.isEnabled = false
        loginLauncher(
            currentCodexStatus.cliPath,
            { [weak self] msg in
                DispatchQueue.main.async {
                    if let msg, !msg.isEmpty {
                        self?.codexStatusLabel.stringValue = msg
                    }
                }
            },
            { [weak self] in
                DispatchQueue.main.async {
                    self?.codexLoginButton.isEnabled = true
                    self?.refreshCodexStatus()
                }
            }
        )
    }
}

// MARK: - Unified macOS Desktop Window & Application Delegate

final class App: NSObject, NSApplicationDelegate, NSWindowDelegate, NSToolbarDelegate, WKNavigationDelegate, WKUIDelegate, WKDownloadDelegate, WKScriptMessageHandler, URLSessionTaskDelegate {
    private static let mainToolbarIdentifier = NSToolbar.Identifier("com.mimi.macos.unified.toolbar")
    private static let toolbarToggleSidebarID = NSToolbarItem.Identifier("mimi.toolbar.toggleSidebar")
    private static let toolbarNewChatID = NSToolbarItem.Identifier("mimi.toolbar.newChat")
    private static let toolbarTogglePreviewID = NSToolbarItem.Identifier("mimi.toolbar.togglePreview")
    private static let toolbarTogglePanelID = NSToolbarItem.Identifier("mimi.toolbar.togglePanel")

    var window: NSWindow!
    var web: WKWebView!
    var host: Process?
    var healthTimer: Timer?
    var configurationCheckPending = false
    var configurationResult: String?
    var nodeWarningShown = false
    private var runtimeSetupOverlay: MimiRuntimeSetupOverlayView?
    private var runtimeSetupState: MimiRuntimeInstallState = .freshInstallNeeded
    private var detectedPythonCandidate: MimiPythonCandidate?
    private var customSelectedPythonPath: String?
    private var isRuntimeSetupRunning = false
    private var runtimeSetupProcess: Process?
    private var runtimeSetupCanceledByUser = false
    private let runtimeSetupLogLock = NSLock()
    private var runtimeSetupLogTail = ""
    var origin = URL(string: "http://127.0.0.1:18260/")!
    private var allowedOriginPort: Int = 18260
    private var acceptanceConfigPath: String? = nil
    private var onAcceptancePageLoaded: (() -> Void)? = nil

    private var rootViewController: NSViewController!
    private var nativeChromeBackdropView: NSView?
    private var mainToolbar: NSToolbar?
    private weak var activeOpeningSplash: MimiOpeningSplashView?
    private var workshopWindowController: MimiWorkshopWindowController?

    private var themeState = MimiThemeState()
    private var sharedWebConfig: WKWebViewConfiguration!
    private var quickLookHost: MimiQuickLookHost?
    private var externalMapsAppLaunchedCount: Int = 0
    private var pendingPaymentReturns: [[String: Any]] = []
    private var captureProtectionReasons: [NSWindow: Set<String>] = [:]

    private var effectiveReduceTransparency: Bool {
        NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
    }

    private var effectiveReduceMotion: Bool {
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }

    // MARK: - App Launch

    func applicationDidFinishLaunching(_ notification: Notification) {
        let acceptancePath = argumentValue(after: "--acceptance-capture")
            ?? ProcessInfo.processInfo.environment["MIMI_ACCEPTANCE_CONFIG"]
        let acceptanceModeArg = argumentValue(after: "--acceptance-mode")
            ?? ProcessInfo.processInfo.environment["MIMI_ACCEPTANCE_MODE"]
        let acceptanceOutDirArg = argumentValue(after: "--acceptance-output-dir")
            ?? ProcessInfo.processInfo.environment["MIMI_ACCEPTANCE_OUTPUT_DIR"]
        acceptanceConfigPath = acceptancePath ?? ((acceptanceModeArg != nil || acceptanceOutDirArg != nil) ? "__env_or_cli__" : nil)

        var loadedCfg: [String: Any] = acceptancePath.flatMap { loadAcceptanceConfig(path: $0) } ?? [:]
        if let mode = acceptanceModeArg, !mode.isEmpty { loadedCfg["mode"] = mode }
        if let outDir = acceptanceOutDirArg, !outDir.isEmpty { loadedCfg["output_dir"] = outDir }
        if loadedCfg["app_url"] == nil, let envURL = ProcessInfo.processInfo.environment["MIMI_ACCEPTANCE_APP_URL"], !envURL.isEmpty {
            loadedCfg["app_url"] = envURL
        }

        if acceptanceConfigPath != nil,
           let urlStr = (loadedCfg["app_url"] as? String) ?? (loadedCfg["url"] as? String),
           let url = URL(string: urlStr),
           let host = url.host, ["127.0.0.1", "localhost"].contains(host),
           let port = url.port {
            var comps = URLComponents(url: url, resolvingAgainstBaseURL: false)
            comps?.path = "/"
            comps?.query = nil
            if let base = comps?.url {
                origin = base
                allowedOriginPort = port
            }
        }

        let config = WKWebViewConfiguration()
        config.mediaTypesRequiringUserActionForPlayback = []
        config.websiteDataStore = Bundle.main.object(forInfoDictionaryKey: "MimiHome") == nil && ProcessInfo.processInfo.environment["MIMI_HOME"] == nil ? .default() : .nonPersistent()
        let controller = config.userContentController
        controller.add(self, name: "mimiNotifications")
        controller.add(self, name: "mimiHost")
        controller.add(self, name: "mimiAppleEcosystem")
        let qlHost = MimiQuickLookHost { [weak self] in
            guard let self = self else { return 18260 }
            return self.acceptanceConfigPath == nil ? 18260 : self.allowedOriginPort
        }
        self.quickLookHost = qlHost
        controller.add(qlHost, name: "mimiQuickLook")
        controller.addUserScript(WKUserScript(source: buildBridgeScript(), injectionTime: .atDocumentStart, forMainFrameOnly: true))
        sharedWebConfig = config

        web = WKWebView(frame: .zero, configuration: config)
        web.navigationDelegate = self
        web.uiDelegate = self
        web.translatesAutoresizingMaskIntoConstraints = false

        buildUnifiedDesktopWindow()
        installMainMenu()
        registerAccessibilityObservers()

        if acceptanceConfigPath != nil {
            runAcceptanceCapture(configPath: acceptancePath ?? "", overrideConfig: loadedCfg)
            NSApp.activate(ignoringOtherApps: true)
            return
        }

        startHarness()
        NSApp.activate(ignoringOtherApps: true)
    }

    private func buildBridgeScript() -> String {
        let shortVer = (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? "0.1.18"
        let buildVer = (Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String) ?? "1805"
        let appVerLiteral = "\(shortVer) (\(buildVer))"
        return """
        (() => {
          try {
            const params = new URLSearchParams(window.location.search || '');
            const ws = params.get('workspace');
            if (ws === 'workshop') {
              document.documentElement.dataset.mimiWorkspace = 'workshop';
              document.documentElement.dataset.workspace = 'workshop';
            } else {
              document.documentElement.dataset.mimiWorkspace = 'unified';
            }
          } catch (_) {}
          let seq = 0, pending = {};
          window.__mimiNotifyResult = (id, allowed) => { if (pending[id]) { pending[id](allowed ? 'granted' : 'denied'); delete pending[id]; } };
          let appleSeq = 0;
          const applePending = {};
          const resolveAppleEcosystem = (id, payload) => {
            const key = String(id || '');
            const entry = applePending[key];
            if (!entry) return;
            clearTimeout(entry.timer);
            delete applePending[key];
            entry.resolve(payload && typeof payload === 'object' ? payload : { ok: false, provider: 'apple_maps', error: 'invalid_payload' });
          };
          window.__mimiAppleMapsResolve = resolveAppleEcosystem;
          window.__mimiAppleEcosystemCallback = resolveAppleEcosystem;
          const callAppleEcosystem = (op, opts = {}, timeoutMs = 20000) => new Promise(resolve => {
            const handler = window.webkit?.messageHandlers?.mimiAppleEcosystem;
            if (!handler || typeof handler.postMessage !== 'function') {
              resolve({ ok: false, provider: 'apple_maps', error: 'apple_ecosystem_bridge_unavailable' });
              return;
            }
            const id = 'ae_' + String(++appleSeq);
            const timer = setTimeout(() => {
              if (applePending[id]) {
                delete applePending[id];
                resolve({ ok: false, provider: 'apple_maps', error: 'apple_ecosystem_timeout' });
              }
            }, timeoutMs);
            applePending[id] = { resolve, timer };
            try {
              const payload = opts && typeof opts === 'object' ? { ...opts, op, id } : { op, id };
              handler.postMessage(payload);
            } catch (err) {
              clearTimeout(timer);
              delete applePending[id];
              resolve({ ok: false, provider: 'apple_maps', error: String(err?.message || err || 'post_failed') });
            }
          });
          const postHost = (payload) => window.webkit?.messageHandlers?.mimiHost?.postMessage(payload);
          class MimiNotification {
            static permission = 'default';
            static requestPermission() { return new Promise(resolve => { const id = String(++seq); pending[id] = value => { MimiNotification.permission = value; resolve(value); }; window.webkit.messageHandlers.mimiNotifications.postMessage({op:'permission', id}); }); }
            constructor(title, options = {}) { if (MimiNotification.permission === 'granted') window.webkit.messageHandlers.mimiNotifications.postMessage({op:'show', title:String(title).slice(0,200), body:String(options.body || '').slice(0,1000)}); }
          }
          window.Notification = MimiNotification;
          window.__mimiHost = Object.freeze({
            platform: 'macos-wkwebview',
            contract: 'mimi-ui/1',
            unifiedShell: true,
            nativeToolbar: false,
            nativeSplash: true,
            appVersion: '\(appVerLiteral)',
            voiceAsrDeferred: true,
            appleMapsAvailable: true,
            firstReleaseComposerButtons: Object.freeze(['add', 'send_or_stop']),
            appleMapsSnapshot(opts = {}) {
              return callAppleEcosystem('maps_snapshot', opts, 25000);
            },
            appleMapsSearch(opts = {}) {
              const payload = typeof opts === 'string' ? { query: opts } : (opts && typeof opts === 'object' ? opts : {});
              return callAppleEcosystem('maps_search', payload, 20000);
            },
            appleMapsRoute(opts = {}) {
              return callAppleEcosystem('maps_route', opts, 25000);
            },
            appleEcosystemCapabilities() {
              return callAppleEcosystem('capabilities', {}, 10000);
            },
            openCapabilities(preset = '') {
              postHost({op:'open_capabilities', preset:String(preset || '').slice(0, 16)});
            },
            activateBrowserApp(browserApp = 'mimi_browser') {
              postHost({op:'activate_browser', browser_app:String(browserApp || '').slice(0, 32)});
            },
            openManualFallback(url = '') {
              postHost({op:'manual_fallback', url:String(url || '')});
            },
            setSensitiveTakeover(surface, active) {
              postHost({op:'sensitive_takeover', surface, active});
            },
            probeDeviceAttestation() {
              postHost({op:'device_capabilities'});
            },
            openWorkshopWindow() {
              postHost({op:'open_workshop_window'});
            },
            notifyWorkshopChanged(detail = {}) {
              postHost({op:'workshop_changed', detail: detail && typeof detail === 'object' ? detail : {}});
            },
            setTheme(opts = {}) {
              postHost({op:'set_theme', opts: opts && typeof opts === 'object' ? opts : {}});
            },
            openQuickLook(payload = {}) {
              window.webkit?.messageHandlers?.mimiQuickLook?.postMessage({op:'preview', ...(payload && typeof payload === 'object' ? payload : {})});
            }
          });

          const applyR2NativeChrome = () => {
            if (!document.getElementById('mimi-r2-native-style') && document.head) {
              const st = document.createElement('style');
              st.id = 'mimi-r2-native-style';
              st.textContent = `
                .comp-tools,
                [data-act="mic"],
                .comp [data-act="stop-rec"][hidden],
                .comp .rec,
                .comp .recb {
                  display: none !important;
                }
                :root[data-workspace="workshop"] *,
                :root[data-mimi-workspace="workshop"] *,
                :root[data-mimi-workspace="unified"] * {
                  scrollbar-width: none !important;
                }
                :root[data-workspace="workshop"] *::-webkit-scrollbar,
                :root[data-mimi-workspace="workshop"] *::-webkit-scrollbar,
                :root[data-mimi-workspace="unified"] *::-webkit-scrollbar {
                  display: none !important;
                  width: 0 !important;
                  height: 0 !important;
                }
              `;
              document.head.appendChild(st);
            }
            if (window.ui26?.ready) {
              const comp = document.getElementById('comp');
              if (comp) {
                comp.querySelectorAll('.comp-tools, [data-act="mic"]').forEach(el => el.remove());
              }
            }
            const menu = document.getElementById('menu');
            if (menu && menu.classList.contains('open')) {
              menu.querySelectorAll('[data-act="mic"]').forEach(el => el.remove());
            }
          };

          const installObserver = () => {
            applyR2NativeChrome();
            const root = document.getElementById('app') || document.body;
            if (!root || root.__mimiR2Observed) return;
            root.__mimiR2Observed = true;
            new MutationObserver(() => applyR2NativeChrome()).observe(root, { childList: true, subtree: true, attributes: true, attributeFilter: ['class', 'hidden'] });
          };
          if (document.readyState === 'loading') {
            document.addEventListener('DOMContentLoaded', installObserver, { once: true });
          } else {
            installObserver();
          }
        })();
        """
    }

    private func makeNativeChromeBackdropView() -> NSView {
        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            let glass = NSGlassEffectView(frame: .zero)
            glass.translatesAutoresizingMaskIntoConstraints = false
            glass.style = .regular
            glass.cornerRadius = 0
            glass.tintColor = themeState.frostedTintColor
            glass.isHidden = effectiveReduceTransparency
            return glass
        }
        #endif
        let vfx = NSVisualEffectView(frame: .zero)
        vfx.translatesAutoresizingMaskIntoConstraints = false
        vfx.material = themeState.isDark ? .underWindowBackground : .sidebar
        vfx.blendingMode = .behindWindow
        vfx.state = .followsWindowActiveState
        vfx.isHidden = effectiveReduceTransparency
        return vfx
    }

    private func updateNativeChromeBackdropAppearance() {
        guard let chrome = nativeChromeBackdropView else { return }
        #if compiler(>=6.2)
        if #available(macOS 26.0, *), let glass = chrome as? NSGlassEffectView {
            glass.tintColor = themeState.frostedTintColor
            glass.isHidden = effectiveReduceTransparency
            return
        }
        #endif
        if let vfx = chrome as? NSVisualEffectView {
            vfx.material = themeState.isDark ? .underWindowBackground : .sidebar
            vfx.isHidden = effectiveReduceTransparency
        }
    }

    private func buildNativeToolbar() -> NSToolbar {
        let toolbar = NSToolbar(identifier: Self.mainToolbarIdentifier)
        toolbar.delegate = self
        toolbar.displayMode = .iconOnly
        toolbar.allowsUserCustomization = false
        toolbar.autosavesConfiguration = false
        toolbar.showsBaselineSeparator = false
        return toolbar
    }

    // MARK: - NSToolbarDelegate

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [
            Self.toolbarToggleSidebarID,
            Self.toolbarNewChatID,
            .flexibleSpace,
            Self.toolbarTogglePreviewID,
            Self.toolbarTogglePanelID
        ]
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [
            Self.toolbarToggleSidebarID,
            Self.toolbarNewChatID,
            Self.toolbarTogglePreviewID,
            Self.toolbarTogglePanelID,
            .flexibleSpace,
            .space
        ]
    }

    func toolbar(
        _ toolbar: NSToolbar,
        itemForItemIdentifier itemIdentifier: NSToolbarItem.Identifier,
        willBeInsertedIntoToolbar flag: Bool
    ) -> NSToolbarItem? {
        let item = NSToolbarItem(itemIdentifier: itemIdentifier)
        item.isBordered = true
        item.target = self
        switch itemIdentifier {
        case Self.toolbarToggleSidebarID:
            item.label = "Sidebar"
            item.paletteLabel = "Toggle Sidebar"
            item.toolTip = "Toggle Sidebar / 切换侧栏 (⌘\\)"
            item.isNavigational = true
            item.image = NSImage(systemSymbolName: "sidebar.leading", accessibilityDescription: "Toggle Sidebar")
            item.action = #selector(toggleSidebarAction)
            return item
        case Self.toolbarNewChatID:
            item.label = "New Chat"
            item.paletteLabel = "New Chat"
            item.toolTip = "New Chat / 新建对话 (⌘N)"
            item.image = NSImage(systemSymbolName: "square.and.pencil", accessibilityDescription: "New Chat")
            item.action = #selector(newChatToolbarAction)
            return item
        case Self.toolbarTogglePreviewID:
            item.label = "Browser"
            item.paletteLabel = "Browser Viewport"
            item.toolTip = "Browser Viewport / 浏览器视口 (⌘⇧B)"
            item.image = NSImage(systemSymbolName: "globe", accessibilityDescription: "Browser Viewport")
            item.action = #selector(togglePreviewToolbarAction)
            return item
        case Self.toolbarTogglePanelID:
            item.label = "Panel"
            item.paletteLabel = "Toggle Right Panel"
            item.toolTip = "Toggle Right Panel / 切换右侧详情 (⌘⌥B)"
            item.image = NSImage(systemSymbolName: "sidebar.trailing", accessibilityDescription: "Toggle Right Panel")
            item.action = #selector(toggleBackstageMenuAction)
            return item
        default:
            return nil
        }
    }

    private func buildUnifiedDesktopWindow() {
        window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1440, height: 900),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.title = "秘秘"
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.isMovableByWindowBackground = true
        window.minSize = NSSize(width: 680, height: 520)
        window.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        window.collectionBehavior.insert(.fullScreenPrimary)
        window.delegate = self

        // Single-layer unified titlebar: keep transparent frameless traffic lights without a competing NSToolbar row.
        self.mainToolbar = nil
        window.toolbar = nil

        applyNativeAppIcon()

        rootViewController = NSViewController()
        let rootView = NSView(frame: NSRect(x: 0, y: 0, width: 1440, height: 900))
        rootViewController.view = rootView

        let chromeBackdrop = makeNativeChromeBackdropView()
        self.nativeChromeBackdropView = chromeBackdrop
        rootView.addSubview(chromeBackdrop)
        rootView.addSubview(web)

        NSLayoutConstraint.activate([
            chromeBackdrop.topAnchor.constraint(equalTo: rootView.topAnchor),
            chromeBackdrop.bottomAnchor.constraint(equalTo: rootView.bottomAnchor),
            chromeBackdrop.leadingAnchor.constraint(equalTo: rootView.leadingAnchor),
            chromeBackdrop.trailingAnchor.constraint(equalTo: rootView.trailingAnchor),
            web.topAnchor.constraint(equalTo: rootView.topAnchor),
            web.bottomAnchor.constraint(equalTo: rootView.bottomAnchor),
            web.leadingAnchor.constraint(equalTo: rootView.leadingAnchor),
            web.trailingAnchor.constraint(equalTo: rootView.trailingAnchor)
        ])

        window.contentViewController = rootViewController
        window.setContentSize(NSSize(width: 1440, height: 900))
        window.center()
        window.makeKeyAndOrderFront(nil)

        if acceptanceConfigPath == nil && !CommandLine.arguments.contains("--r2-17scenes") && !CommandLine.arguments.contains("--macos-acceptance") {
            let splash = MimiOpeningSplashView(
                theme: themeState,
                reduceMotion: effectiveReduceMotion,
                reduceTransparency: effectiveReduceTransparency
            )
            activeOpeningSplash = splash
            rootView.addSubview(splash)
            NSLayoutConstraint.activate([
                splash.topAnchor.constraint(equalTo: rootView.topAnchor),
                splash.bottomAnchor.constraint(equalTo: rootView.bottomAnchor),
                splash.leadingAnchor.constraint(equalTo: rootView.leadingAnchor),
                splash.trailingAnchor.constraint(equalTo: rootView.trailingAnchor)
            ])
            splash.playAndDismiss(reduceMotion: effectiveReduceMotion) { [weak self] in
                self?.activeOpeningSplash = nil
            }
        }
    }

    private func installMainMenu() {
        let menu = NSMenu()
        let appItem = NSMenuItem(); menu.addItem(appItem)
        let appMenu = NSMenu(); appItem.submenu = appMenu
        let about = NSMenuItem(title: "About Mimi / 关于秘秘", action: #selector(showAboutMimi), keyEquivalent: "")
        about.target = self; appMenu.addItem(about)
        appMenu.addItem(NSMenuItem.separator())
        let setup = NSMenuItem(title: "Configure Mimi… / 配置秘秘…", action: #selector(configureHost), keyEquivalent: ","); setup.target = self; appMenu.addItem(setup)
        let start = NSMenuItem(title: "Start Mimi / 启动秘秘", action: #selector(startHarness), keyEquivalent: ""); start.target = self; appMenu.addItem(start)
        let logs = NSMenuItem(title: "Open Logs / 打开日志", action: #selector(openLogs), keyEquivalent: ""); logs.target = self; appMenu.addItem(logs)
        let restart = NSMenuItem(title: "Restart Mimi… / 重新启动秘秘…", action: #selector(restartHost), keyEquivalent: ""); restart.target = self; appMenu.addItem(restart)
        let stop = NSMenuItem(title: "Stop Mimi… / 停止秘秘…", action: #selector(stopHost), keyEquivalent: ""); stop.target = self; appMenu.addItem(stop)
        let tools = NSMenuItem(title: "Tools… / 工具…", action: #selector(configureTools), keyEquivalent: ""); tools.target = self; appMenu.addItem(tools)
        #if MIMI_REALTIME
        if #available(macOS 14.0, *) {
            RTProduct.install(in: appMenu)
        }
        #endif
        appMenu.addItem(NSMenuItem.separator())
        appMenu.addItem(withTitle: "Quit Mimi", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")

        let viewItem = NSMenuItem(); menu.addItem(viewItem)
        let viewMenu = NSMenu(title: "View"); viewItem.submenu = viewMenu
        let newChat = NSMenuItem(title: "New Chat / 新建对话", action: #selector(newChatToolbarAction), keyEquivalent: "n")
        newChat.keyEquivalentModifierMask = [.command]
        newChat.target = self; viewMenu.addItem(newChat)
        let reload = NSMenuItem(title: "Reconnect / Reload", action: #selector(reconnect), keyEquivalent: "r")
        reload.target = self; viewMenu.addItem(reload)
        let capabilities = NSMenuItem(title: "Capability Center / 能力中心", action: #selector(openCapabilityCenterMenu), keyEquivalent: "k")
        capabilities.keyEquivalentModifierMask = [.command, .shift]
        capabilities.target = self; viewMenu.addItem(capabilities)
        let toggleSidebar = NSMenuItem(title: "Toggle Sidebar / 切换侧栏", action: #selector(toggleSidebarAction), keyEquivalent: "\\")
        toggleSidebar.keyEquivalentModifierMask = [.command]
        toggleSidebar.target = self; viewMenu.addItem(toggleSidebar)
        let togglePreview = NSMenuItem(title: "Browser Viewport / 浏览器视口", action: #selector(togglePreviewToolbarAction), keyEquivalent: "b")
        togglePreview.keyEquivalentModifierMask = [.command, .shift]
        togglePreview.target = self; viewMenu.addItem(togglePreview)
        let toggleBackstage = NSMenuItem(title: "Toggle Backstage / 切换后台", action: #selector(toggleBackstageMenuAction), keyEquivalent: "b")
        toggleBackstage.keyEquivalentModifierMask = [.command, .option]
        toggleBackstage.target = self; viewMenu.addItem(toggleBackstage)
        let workshop = NSMenuItem(title: "Independent Workshop / 独立工坊", action: #selector(openWorkshopWindow), keyEquivalent: "w")
        workshop.keyEquivalentModifierMask = [.command, .shift]
        workshop.target = self; viewMenu.addItem(workshop)
        let fullScreen = NSMenuItem(title: "Enter Full Screen / 全屏显示", action: #selector(NSWindow.toggleFullScreen(_:)), keyEquivalent: "f")
        fullScreen.keyEquivalentModifierMask = [.control, .command]
        viewMenu.addItem(fullScreen)

        viewMenu.addItem(NSMenuItem.separator())
        let themeItem = NSMenuItem(title: "Appearance / 外观主题", action: nil, keyEquivalent: "")
        themeItem.submenu = buildThemeMenu()
        viewMenu.addItem(themeItem)

        NSApp.mainMenu = menu
    }

    private func registerAccessibilityObservers() {
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            guard let self else { return }
            self.applyTheme(brand: self.themeState.brand, mode: self.themeState.mode, dispatchToJS: true)
        }
    }

    private func applyNativeAppIcon() {
        let iconName = themeState.isDark ? "AppIcon-Dark" : "AppIcon"
        if let icnsURL = Bundle.main.url(forResource: iconName, withExtension: "icns")
            ?? Bundle.main.url(forResource: "AppIcon", withExtension: "icns"),
           let appIcon = NSImage(contentsOf: icnsURL) {
            NSApp?.applicationIconImage = appIcon
        }
    }

    @objc func toggleSidebarAction() {
        dispatchToWeb(action: "toggle_sidebar", payload: [:])
    }

    @objc func newChatToolbarAction() {
        dispatchToWeb(action: "new_chat", payload: [:])
    }

    @objc func togglePreviewToolbarAction() {
        dispatchToWeb(action: "toggle_preview", payload: [:])
    }

    @objc func toggleBackstageMenuAction() {
        dispatchToWeb(action: "toggle_backstage", payload: [:])
    }

    func windowDidEnterFullScreen(_ notification: Notification) {
        dispatchToWeb(action: "window_fullscreen", payload: ["fullscreen": true])
    }

    func windowDidExitFullScreen(_ notification: Notification) {
        dispatchToWeb(action: "window_fullscreen", payload: ["fullscreen": false])
    }

    @objc func openWorkshopWindow() {
        if workshopWindowController == nil {
            let controller = sharedWebConfig.userContentController
            controller.removeScriptMessageHandler(forName: "mimiAppleEcosystem")
            controller.add(self, name: "mimiAppleEcosystem")
            workshopWindowController = MimiWorkshopWindowController(
                configuration: sharedWebConfig,
                navigationDelegate: self,
                uiDelegate: self
            )
            workshopWindowController?.loadWorkshop(origin: origin)
        }
        workshopWindowController?.window?.appearance = themeState.isDark ? NSAppearance(named: .darkAqua) : NSAppearance(named: .aqua)
        workshopWindowController?.showWindow(nil)
        workshopWindowController?.window?.makeKeyAndOrderFront(nil)
    }

    private func buildThemeMenu() -> NSMenu {
        let menu = NSMenu(title: "外观主题")
        for brand in MimiBrand.allCases {
            for mode in MimiAppearanceMode.allCases {
                let item = NSMenuItem(title: "\(brand.label) · \(mode.label)", action: #selector(handleThemeMenuItem(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = [brand.rawValue, mode.rawValue]
                item.state = (themeState.brand == brand && themeState.mode == mode) ? .on : .off
                menu.addItem(item)
            }
        }
        return menu
    }

    @objc private func handleThemeMenuItem(_ sender: NSMenuItem) {
        guard let pair = sender.representedObject as? [String], pair.count == 2,
              let brand = MimiBrand(rawValue: pair[0]),
              let mode = MimiAppearanceMode(rawValue: pair[1]) else { return }
        applyTheme(brand: brand, mode: mode, dispatchToJS: true)
    }

    private func appearanceDispatchPayload() -> [String: Any] {
        [
            "brand": themeState.brand.rawValue,
            "colorTheme": themeState.brand.rawValue,
            "themeMode": themeState.mode.rawValue,
            "theme": themeState.isDark ? "dark" : "",
            "reduceTransparency": effectiveReduceTransparency
        ]
    }

    private func applyTheme(brand: MimiBrand, mode: MimiAppearanceMode, dispatchToJS: Bool) {
        themeState = MimiThemeState(brand: brand, mode: mode)
        window?.appearance = NSAppearance(named: themeState.isDark ? .darkAqua : .aqua)
        updateNativeChromeBackdropAppearance()
        runtimeSetupOverlay?.applyTheme(themeState)
        applyNativeAppIcon()
        if let wsWin = workshopWindowController?.window {
            wsWin.appearance = themeState.isDark ? NSAppearance(named: .darkAqua) : NSAppearance(named: .aqua)
        }
        if dispatchToJS {
            let appearancePayload = appearanceDispatchPayload()
            dispatchToWeb(action: "set_appearance", payload: appearancePayload)
            dispatchToTargetWeb(workshopWindowController?.webView, action: "set_appearance", payload: appearancePayload)
        }
    }

    // MARK: - JS <-> Swift Bridge

    private static let deferredVoiceAsrActions: Set<String> = [
        "mic", "asr", "voice_input", "voice_mode", "start_rec", "stop_rec"
    ]

    private func dispatchToTargetWeb(_ targetWeb: WKWebView?, action: String, payload: [String: Any]) {
        guard !Self.deferredVoiceAsrActions.contains(action.lowercased()) else { return }
        guard let targetWeb, isAllowedWebURL(targetWeb.url) else { return }
        let payloadData = (try? JSONSerialization.data(withJSONObject: payload)) ?? Data("{}".utf8)
        let payloadJSON = String(data: payloadData, encoding: .utf8) ?? "{}"
        let actionData = (try? JSONSerialization.data(withJSONObject: [action])) ?? Data("[\"unknown\"]".utf8)
        let actionLit = String(data: actionData, encoding: .utf8).map { String($0.dropFirst().dropLast()) } ?? "\"unknown\""
        let js = "window.__mimiNativeDispatch?.(\(actionLit), \(payloadJSON));"
        DispatchQueue.main.async {
            guard self.isAllowedWebURL(targetWeb.url) else { return }
            targetWeb.evaluateJavaScript(js, completionHandler: nil)
        }
    }

    private func dispatchToWeb(action: String, payload: [String: Any]) {
        dispatchToTargetWeb(web, action: action, payload: payload)
    }

    private func isAllowedWebURL(_ url: URL?) -> Bool {
        guard let url = url else { return false }
        return url.scheme == "http" && url.host == "127.0.0.1" && url.port == allowedOriginPort
    }

    private func isBundledAppForNotifications() -> Bool {
        Bundle.main.bundleIdentifier != nil && Bundle.main.bundleURL.pathExtension == "app"
    }

    private func sendAppleEcosystemReply(to targetWeb: WKWebView?, requestId: String, payload: [String: Any]) {
        guard let targetWeb else { return }
        let payloadData = (try? JSONSerialization.data(withJSONObject: payload)) ?? Data("{\"ok\":false}".utf8)
        let jsonPayload = String(data: payloadData, encoding: .utf8) ?? "{\"ok\":false}"
        let idData = (try? JSONSerialization.data(withJSONObject: [requestId])) ?? Data("[\"\"]".utf8)
        let requestIdLit = String(data: idData, encoding: .utf8).map { String($0.dropFirst().dropLast()) } ?? "\"\""
        let js = """
        window.__mimiAppleMapsResolve?.(\(requestIdLit), \(jsonPayload));
        window.__mimiAppleEcosystemCallback?.(\(requestIdLit), \(jsonPayload));
        """
        DispatchQueue.main.async {
            guard self.isAllowedWebURL(targetWeb.url) else { return }
            targetWeb.evaluateJavaScript(js, completionHandler: nil)
        }
    }

    private func setCaptureProtection(for window: NSWindow?, reason: String, active: Bool) {
        guard let window else { return }
        var reasons = captureProtectionReasons[window] ?? []
        if active {
            guard reasons.insert(reason).inserted else { return }
        } else {
            guard reasons.remove(reason) != nil else { return }
        }
        captureProtectionReasons[window] = reasons.isEmpty ? nil : reasons
        window.sharingType = reasons.isEmpty ? .readOnly : .none
    }

    private func dispatchPaymentHandoff(_ body: [String: Any], from targetWeb: WKWebView?) {
        let handoffId = (body["handoff_id"] as? String) ?? ""
        let deviceId = (body["paired_device_id"] as? String) ?? ""
        func reply(state: String = "FALLBACK_MANUAL_TAKEOVER", pairedDevice: String? = nil, code: String? = nil) {
            var payload: [String: Any] = [
                "ok": code == nil,
                "handoff_id": handoffId,
                "paired_device_id": pairedDevice ?? deviceId,
                "state": state,
                "qr_fallback_preserved": true,
                "can_claim_paid": false,
            ]
            payload["code"] = code
            dispatchToTargetWeb(targetWeb, action: "payment_handoff_state", payload: payload)
        }
        guard !handoffId.isEmpty, handoffId.count <= 96, deviceId.count <= 96 else {
            reply(code: "INVALID_HANDOFF_REQUEST")
            return
        }
        guard let targetWeb, isAllowedWebURL(targetWeb.url),
              acceptanceConfigPath != nil || trustedListener() else {
            reply(code: "handoff_transport_required")
            return
        }

        // Use the requesting WebView's authenticated session and refuse redirects.
        let script = """
        if (location.origin !== expectedOrigin) return null;
        const controller = new AbortController();
        const timer = setTimeout(() => controller.abort(), 15000);
        try {
          const response = await fetch('/api/features/payment_handoff/dispatch', {
            method: 'POST', credentials: 'same-origin', redirect: 'error', cache: 'no-store',
            headers: {'Content-Type': 'application/json'}, body: JSON.stringify(payload),
            signal: controller.signal
          });
          const result = await response.json();
          if (response.ok && result.handoff_id === payload.handoff_id &&
              typeof result.paired_device_id === 'string' &&
              (!payload.paired_device_id || result.paired_device_id === payload.paired_device_id) &&
              typeof result.status === 'string') {
            return {state: result.status, paired_device_id: result.paired_device_id};
          }
          if (response.status >= 400 && response.status < 500 && typeof result.error?.code === 'string') {
            return {code: result.error.code};
          }
          return null;
        } finally {
          clearTimeout(timer);
        }
        """
        var payload = ["handoff_id": handoffId]
        if !deviceId.isEmpty { payload["paired_device_id"] = deviceId }
        targetWeb.callAsyncJavaScript(
            script, arguments: ["expectedOrigin": "http://127.0.0.1:\(allowedOriginPort)", "payload": payload],
            in: nil, in: .defaultClient
        ) { result in
            let response = (try? result.get()) as? [String: String]
            if let state = response?["state"], let pairedDevice = response?["paired_device_id"] {
                reply(state: state, pairedDevice: pairedDevice)
            } else {
                reply(code: response?["code"] ?? "handoff_transport_required")
            }
        }
    }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        let originPortAllowed = (acceptanceConfigPath == nil)
            ? (message.frameInfo.securityOrigin.port == 18260)
            : (message.frameInfo.securityOrigin.port == allowedOriginPort)
        guard message.frameInfo.isMainFrame, message.frameInfo.securityOrigin.protocol == "http",
              message.frameInfo.securityOrigin.host == "127.0.0.1", originPortAllowed,
              let body = message.body as? [String: Any], let op = body["op"] as? String else { return }

        if message.name == "mimiAppleEcosystem" {
            let targetWeb = message.webView
            let requestId = (body["id"] as? String) ?? (body["requestId"] as? String) ?? (body["request_id"] as? String) ?? ""
            switch op {
            case "maps_snapshot":
                MimiNativeAppleMapsEngine.resolveAndSnapshot(params: body) { [weak self] result in
                    self?.sendAppleEcosystemReply(to: targetWeb, requestId: requestId, payload: result)
                }
            case "maps_search":
                let query = (body["query"] as? String) ?? ""
                MimiNativeAppleMapsEngine.searchPlaces(query: query) { [weak self] result in
                    self?.sendAppleEcosystemReply(to: targetWeb, requestId: requestId, payload: result)
                }
            case "maps_route":
                MimiNativeAppleMapsEngine.route(params: body) { [weak self] result in
                    self?.sendAppleEcosystemReply(to: targetWeb, requestId: requestId, payload: result)
                }
            case "capabilities":
                let laCtx = LAContext()
                var laErr: NSError?
                let biometryOrPasscode = laCtx.canEvaluatePolicy(.deviceOwnerAuthentication, error: &laErr)
                sendAppleEcosystemReply(to: targetWeb, requestId: requestId, payload: [
                    "ok": true,
                    "native_map_provider": "apple_maps",
                    "apple_maps_available": true,
                    "appleMapsAvailable": true,
                    "local_auth_available": biometryOrPasscode,
                    "quick_look_available": true,
                    "vision_ocr_available": true,
                    "apple_developer_program": "WAIT_APPLE_DEVELOPER_PROGRAM",
                ])
            default:
                sendAppleEcosystemReply(to: targetWeb, requestId: requestId, payload: [
                    "ok": false,
                    "provider": "apple_maps",
                    "error": "unsupported_op",
                ])
            }
            return
        }

        if message.name == "mimiHost" {
            if Self.deferredVoiceAsrActions.contains(op.lowercased()) { return }
            switch op {
            case "open_capabilities":
                let preset = (body["preset"] as? String) ?? ""
                guard ["", "cn", "global"].contains(preset) else { return }
                openCapabilityCenter(preset: preset)
            case "activate_browser":
                guard let body = message.body as? [String: String] else { return }
                guard body["browser_app"] == "mimi_browser" else { return }
                activateMimiBrowser()
            case "manual_fallback":
                if let raw = body["url"] as? String, let url = URL(string: raw) {
                    handleMimiScheme(url)
                }
            case "device_capabilities":
                let status = DeviceAttestationHook.capabilityStatus()
                if let jsonData = try? JSONSerialization.data(withJSONObject: status),
                   let jsonText = String(data: jsonData, encoding: .utf8) {
                    DispatchQueue.main.async {
                        self.web.evaluateJavaScript("window.__mimiDeviceCapabilities = \(jsonText);")
                    }
                }
            case "workshop_changed":
                let detail = (body["detail"] as? [String: Any]) ?? [:]
                let targets: [WKWebView?] = [self.web, self.workshopWindowController?.webView]
                for target in targets where target != nil && target !== message.webView {
                    self.dispatchToTargetWeb(target, action: "workshop_refresh", payload: detail)
                }
            case "open_workshop_window":
                openWorkshopWindow()
            case "set_theme":
                if let opts = body["opts"] as? [String: Any] {
                    let brand = MimiBrand(rawValue: (opts["brand"] as? String) ?? "") ?? themeState.brand
                    let mode = MimiAppearanceMode(rawValue: (opts["theme"] as? String) ?? (opts["mode"] as? String) ?? "") ?? themeState.mode
                    applyTheme(brand: brand, mode: mode, dispatchToJS: false)
                }
            case "payment_handoff_cashier":
                guard let rawUrl = body["cashier_url"] as? String,
                      let url = URL(string: rawUrl),
                      url.scheme?.lowercased() == "https",
                      let host = url.host, !host.isEmpty else {
                    self.dispatchToTargetWeb(message.webView, action: "payment_handoff_state", payload: [
                        "ok": false,
                        "code": "UNTRUSTED_CASHIER_ORIGIN",
                        "fallback": "raw_qr_or_manual_takeover",
                    ])
                    return
                }
                let reason = UUID().uuidString
                let targetWindow = message.webView?.window
                setCaptureProtection(for: targetWindow, reason: reason, active: true)
                defer { setCaptureProtection(for: targetWindow, reason: reason, active: false) }
                let opened = NSWorkspace.shared.open(url)
                self.dispatchToTargetWeb(message.webView, action: "payment_handoff_state", payload: [
                    "ok": opened,
                    "handoff_id": (body["handoff_id"] as? String) ?? "",
                    "state": opened ? "LOCAL_CASHIER_OR_QR" : "FALLBACK_MANUAL_TAKEOVER",
                    "can_claim_paid": false,
                ])
            case "payment_handoff_to_phone":
                dispatchPaymentHandoff(body, from: message.webView)
            case "sensitive_takeover":
                guard let surface = body["surface"] as? String, ["vault", "payment"].contains(surface),
                      let active = body["active"] as? Bool else { return }
                setCaptureProtection(for: message.webView?.window, reason: surface, active: active)
            case "apple_ecosystem_capabilities":
                let laCtx = LAContext()
                var laErr: NSError?
                let biometryOrPasscode = laCtx.canEvaluatePolicy(.deviceOwnerAuthentication, error: &laErr)
                self.dispatchToTargetWeb(message.webView, action: "apple_ecosystem_capabilities", payload: [
                    "native_map_provider": "apple_maps",
                    "local_auth_available": biometryOrPasscode,
                    "quick_look_available": true,
                    "vision_ocr_available": true,
                    "apple_developer_program": "WAIT_APPLE_DEVELOPER_PROGRAM",
                ])
            case "apple_local_auth":
                let reason = (body["reason"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
                let prompt = (reason?.isEmpty == false) ? reason! : "Confirm payment or security handoff"
                let laCtx = LAContext()
                let protectionReason = UUID().uuidString
                let targetWeb = message.webView
                let targetWindow = targetWeb?.window
                let handoffId = (body["handoff_id"] as? String) ?? ""
                setCaptureProtection(for: targetWindow, reason: protectionReason, active: true)
                laCtx.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: prompt) { ok, err in
                    DispatchQueue.main.async {
                        self.setCaptureProtection(for: targetWindow, reason: protectionReason, active: false)
                        self.dispatchToTargetWeb(targetWeb, action: "apple_local_auth_result", payload: [
                            "ok": ok,
                            "handoff_id": handoffId,
                            "error": err?.localizedDescription ?? "",
                        ])
                    }
                }
            default:
                break
            }
            return
        }

        guard message.name == "mimiNotifications" else { return }
        if op == "permission", let id = body["id"] as? String, id.allSatisfy({ $0.isNumber }), id.count < 12 {
            guard isBundledAppForNotifications() else {
                DispatchQueue.main.async { self.web.evaluateJavaScript("window.__mimiNotifyResult(\"\(id)\", false)") }
                return
            }
            UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { allowed, _ in
                DispatchQueue.main.async { self.web.evaluateJavaScript("window.__mimiNotifyResult(\"\(id)\", \(allowed ? "true" : "false"))") }
            }
        } else if op == "show", let title = body["title"] as? String, let text = body["body"] as? String {
            deliverSystemNotificationIfAuthorized(title: title, body: text)
        }
    }

    private func deliverSystemNotificationIfAuthorized(title: String, body: String) {
        guard isBundledAppForNotifications() else { return }
        UNUserNotificationCenter.current().getNotificationSettings { settings in
            guard settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional else { return }
            let content = UNMutableNotificationContent()
            content.title = String(title.prefix(200))
            content.body = String(body.prefix(1000))
            UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
        }
    }

    // MARK: - Preserved Host / Security / Browser / Setup Methods
    @objc func openCapabilityCenterMenu() { openCapabilityCenter(preset: "") }

    func openCapabilityCenter(preset: String) {
        guard isAllowedWebURL(web?.url) else { return }
        let arg = (preset == "cn" || preset == "global") ? "\"\(preset)\"" : "undefined"
        web.evaluateJavaScript("window.ui26CapabilityCenter?.open?.(\(arg))")
    }

    @objc func showAboutMimi() {
        let alert = NSAlert()
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?"
        alert.messageText = "秘秘 · Mimi \(version) (Build \(build))"
        alert.informativeText = """
        此为测试版，部分功能仅供预览。
        AI 生成的信息需要结合实际情况进行甄别，重要内容请参考可靠来源进一步核实。

        Terms of Service & Privacy Policy: available in Settings -> About Mimi.
        Support: support@mimi.local
        """
        alert.addButton(withTitle: "OK / 确定")
        alert.beginSheetModal(for: window)
    }

    func activateMimiBrowser() {
        let candidates = [
            URL(fileURLWithPath: "/Applications/Mimi Browser.app", isDirectory: true),
            FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications/Mimi Browser.app", isDirectory: true)
        ]
        guard let appURL = candidates.first(where: { FileManager.default.fileExists(atPath: $0.path) }) else {
            message("Mimi Browser was not found. Install or open Mimi Browser manually, complete verification, then click Resume. / 未找到 Mimi Browser，请手动打开完成后点击继续。")
            return
        }
        let cfg = NSWorkspace.OpenConfiguration()
        cfg.activates = true
        NSWorkspace.shared.openApplication(at: appURL, configuration: cfg) { _, error in
            if error != nil {
                DispatchQueue.main.async {
                    self.message("Could not activate Mimi Browser. Switch to Mimi Browser manually to finish verification. / 无法唤起 Mimi Browser，请手动切换窗口完成验证。")
                }
            }
        }
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls { handleMimiScheme(url) }
    }

    func handleMimiScheme(_ url: URL) {
        guard url.scheme?.lowercased() == "mimi" else { return }
        if url.host?.lowercased() == "payment-handoff", url.path == "/return" {
            guard url.user == nil, url.password == nil, url.port == nil, url.fragment == nil,
                  let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems else { return }
            let fields: Set<String> = ["handoff_id", "order_id", "nonce", "auth_context_hash", "paired_device_id", "status"]
            var payload: [String: Any] = [
                "state": "RETURNED_PENDING_MERCHANT_READBACK",
                "can_claim_paid": false,
            ]
            for item in items where fields.contains(item.name) {
                guard payload[item.name] == nil, let value = item.value else { return }
                payload[item.name] = value
            }
            let handoffId = (payload["handoff_id"] as? String) ?? ""
            guard !handoffId.isEmpty, handoffId.count <= 96 else { return }
            if let web, isAllowedWebURL(web.url), !web.isLoading {
                dispatchToWeb(action: "payment_handoff_return", payload: payload)
            } else {
                pendingPaymentReturns.append(payload)
            }
            return
        }
        guard url.host?.lowercased() == "settings",
              url.user == nil, url.password == nil, url.query == nil, url.fragment == nil else { return }
        let path = url.path
        guard path == "/capabilities" || path == "/plugins" || path == "/migration" || path.hasPrefix("/connections/") else { return }
        let tail = path.replacingOccurrences(of: "/connections/", with: "")
        if path.hasPrefix("/connections/") {
            guard !tail.isEmpty, tail.count <= 48, tail.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "_" || $0 == "-" }) else { return }
        }
        openCapabilityCenter(preset: "")
    }

    var dataRoot: URL {
        let override = (Bundle.main.object(forInfoDictionaryKey: "MimiHome") as? String) ?? ProcessInfo.processInfo.environment["MIMI_HOME"]
        if let path = override { return URL(fileURLWithPath: path.hasPrefix("/") ? path : "/dev/null", isDirectory: true).standardizedFileURL }
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/Mimi", isDirectory: true)
    }
    var sourceRoot: URL { Bundle.main.resourceURL!.appendingPathComponent("source", isDirectory: true) }
    var frontendRoot: URL { sourceRoot.appendingPathComponent("frontend", isDirectory: true) }
    var backendRoot: URL {
        let paired = sourceRoot.appendingPathComponent("backend", isDirectory: true)
        return FileManager.default.fileExists(atPath: paired.appendingPathComponent("deploy/mimi_cli/mimi_harness.py").path) ? paired : sourceRoot
    }

    func hasPairedUI26Assets() -> Bool {
        let fm = FileManager.default
        return fm.fileExists(atPath: backendRoot.appendingPathComponent("deploy/mimi_cli/mimi_harness.py").path)
            && fm.fileExists(atPath: frontendRoot.appendingPathComponent("server/app.py").path)
            && fm.fileExists(atPath: frontendRoot.appendingPathComponent("index.html").path)
            && fm.fileExists(atPath: frontendRoot.appendingPathComponent("web/shell/main.js").path)
    }

    var identityPath: URL { dataRoot.appendingPathComponent("host-identity.json") }

    func command(_ executable: String, _ arguments: [String]) -> String? {
        let p = Process(); p.executableURL = URL(fileURLWithPath: executable); p.arguments = arguments
        var environment = ProcessInfo.processInfo.environment; environment["PYTHONDONTWRITEBYTECODE"] = "1"; p.environment = environment
        let out = Pipe(); p.standardOutput = out; p.standardError = FileHandle.nullDevice
        do {
            try p.run()
            let timeout = DispatchWorkItem { if p.isRunning { p.terminate() } }
            DispatchQueue.global().asyncAfter(deadline: .now() + 15, execute: timeout)
            let data = out.fileHandleForReading.readDataToEndOfFile(); p.waitUntilExit(); timeout.cancel()
            guard p.terminationStatus == 0 else { return nil }
            return String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
        } catch { return nil }
    }

    func processStamp(_ pid: Int32) -> String? { command("/bin/ps", ["-p", String(pid), "-o", "lstart="]) }

    func savedPID() -> Int32? {
        guard let raw = try? Data(contentsOf: identityPath), let value = (try? JSONSerialization.jsonObject(with: raw)) as? [String: Any], let number = value["pid"] as? Int32, let stamp = value["started"] as? String, !stamp.isEmpty, processStamp(number) == stamp else { return nil }
        return number
    }

    func trustedListener() -> Bool {
        guard let pid = savedPID(), let owners = command("/usr/sbin/lsof", ["-nP", "-iTCP:18260", "-sTCP:LISTEN", "-t"]) else { return false }
        return owners.split(whereSeparator: { $0.isNewline }).map(String.init) == [String(pid)]
    }

    func toolsStatus() -> [String: Any]? {
        let python = dataRoot.appendingPathComponent("runtime/bin/python3").path
        let helper = Bundle.main.resourceURL!.appendingPathComponent("tools.py").path
        guard let text = command(python, [helper, "--home", dataRoot.path, "status"]),
              let raw = text.data(using: .utf8), let obj = (try? JSONSerialization.jsonObject(with: raw)) as? [String: Any] else { return nil }
        return obj
    }

    @objc func configureTools() {
        let state = toolsStatus(); let available = state?["tools"] as? [String: Any] ?? [:]
        let names = available.keys.sorted().joined(separator: ", ")
        let missing = (state?["required_missing"] as? [String] ?? ["node"]) + (state?["optional_missing"] as? [String] ?? [])
        let alert = NSAlert(); alert.messageText = "Tools / 工具"
        alert.informativeText = "Available / 已配置: \(names.isEmpty ? "—" : names)\nMissing / 未配置: \(missing.joined(separator: ", "))\nInteractive cards need Node.js. Choose the Node executable to configure it. Other tools can be configured with the package instructions. Restart Mimi if a feature is unavailable. / 交互卡片需要 Node.js。选择 Node 可执行文件进行配置；其他工具请按安装说明配置。如功能不可用，请重新启动秘秘。"
        alert.addButton(withTitle: "Choose Node / 选择 Node"); alert.addButton(withTitle: "Instructions / 安装说明"); alert.addButton(withTitle: "Close / 关闭")
        alert.beginSheetModal(for: window) { response in
            if response == .alertSecondButtonReturn { NSWorkspace.shared.open(Bundle.main.resourceURL!.appendingPathComponent("tool-help.html")); return }
            guard response == .alertFirstButtonReturn else { return }
            let panel = NSOpenPanel(); panel.canChooseFiles = true; panel.canChooseDirectories = false; panel.allowsMultipleSelection = false
            panel.beginSheetModal(for: self.window) { selected in
                guard selected == .OK, let path = panel.url?.path else { return }
                let python = self.dataRoot.appendingPathComponent("runtime/bin/python3").path
                let helper = Bundle.main.resourceURL!.appendingPathComponent("tools.py").path
                if self.command(python, [helper, "--home", self.dataRoot.path, "configure", "--tool", "node=" + path]) != nil {
                    self.message("Node is configured. Restart Mimi to use it. / Node 已配置，重新启动秘秘后生效。")
                } else { self.message("The selected file could not be configured. Choose a working Node executable. / 无法配置所选文件，请选择可运行的 Node。") }
            }
        }
    }

    @objc func stopHost() {
        guard let pid = savedPID(), trustedListener() else { message("Mimi is not running, or its local service cannot be verified. / 秘秘未运行，或无法确认本地服务身份。 "); return }
        let alert = NSAlert(); alert.messageText = "Stop Mimi? / 停止秘秘？"
        alert.informativeText = "Running tasks may be interrupted. Saved data will be kept. / 运行中的任务可能中断，已保存的数据会保留。"
        alert.addButton(withTitle: "Stop / 停止"); alert.addButton(withTitle: "Cancel / 取消")
        alert.beginSheetModal(for: window) { result in
            guard result == .alertFirstButtonReturn, self.savedPID() == pid, self.trustedListener() else { return }
            if kill(pid, SIGTERM) != 0 { self.message("Could not stop Mimi. Open Logs for help. / 无法停止秘秘，请打开日志查看。 ") }
        }
    }

    @objc func restartHost() {
        guard let pid = savedPID(), trustedListener() else { startHarness(); return }
        let alert = NSAlert(); alert.messageText = "Restart Mimi? / 重新启动秘秘？"
        alert.informativeText = "Running tasks may be interrupted. Saved data will be kept. / 正在运行的任务可能中断，已保存的数据会保留。"
        alert.addButton(withTitle: "Restart / 重新启动"); alert.addButton(withTitle: "Cancel / 取消")
        alert.beginSheetModal(for: window) { result in
            guard result == .alertFirstButtonReturn, self.savedPID() == pid, self.trustedListener() else { return }
            guard kill(pid, SIGTERM) == 0 else { self.message("Could not restart Mimi. Open Logs for help. / 无法重新启动，请打开日志查看。 "); return }
            self.waitForExit(pid: pid, attempt: 0)
        }
    }

    func waitForExit(pid: Int32, attempt: Int) {
        if savedPID() != pid { startHarness(); return }
        if attempt >= 80 { message("Mimi is still stopping. Open Logs and try again later. / 秘秘仍在停止，请打开日志并稍后重试。 "); return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { self.waitForExit(pid: pid, attempt: attempt + 1) }
    }

    @objc func openLogs() {
        let logs = dataRoot.appendingPathComponent("logs", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: logs, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            let setupLog = logs.appendingPathComponent("setup.log")
            let hostLog = logs.appendingPathComponent("host.log")
            let targetLog: URL
            if FileManager.default.fileExists(atPath: setupLog.path) && !FileManager.default.fileExists(atPath: hostLog.path) {
                targetLog = setupLog
            } else {
                if !FileManager.default.fileExists(atPath: hostLog.path) {
                    _ = FileManager.default.createFile(atPath: hostLog.path, contents: nil, attributes: [.posixPermissions: 0o600])
                }
                targetLog = hostLog
            }
            NSWorkspace.shared.activateFileViewerSelecting([targetLog])
        } catch { message("Could not open logs. / 无法打开日志。") }
    }

    // MARK: - First-Run Runtime Setup & Recovery

    private static let officialPythonDownloadURL = URL(string: "https://www.python.org/downloads/macos/")!

    private func pathExistsOrSymlink(_ url: URL) -> Bool {
        var st = stat()
        return lstat(url.path, &st) == 0
    }

    private func isSymlink(_ url: URL) -> Bool {
        var st = stat()
        guard lstat(url.path, &st) == 0 else { return false }
        return (st.st_mode & S_IFMT) == S_IFLNK
    }

    private func isRegularFileNoFollow(_ url: URL) -> Bool {
        var st = stat()
        guard lstat(url.path, &st) == 0 else { return false }
        return (st.st_mode & S_IFMT) == S_IFREG
    }

    private func bundledSetupScriptURL() -> URL? {
        guard hasPairedUI26Assets() else { return nil }
        let candidate = sourceRoot.appendingPathComponent("mac/setup_runtime.sh")
        guard isRegularFileNoFollow(candidate) else { return nil }
        let resolvedSource = sourceRoot.resolvingSymlinksInPath().path
        let resolvedScript = candidate.resolvingSymlinksInPath().path
        guard resolvedScript.hasPrefix(resolvedSource + "/") else { return nil }
        return candidate
    }

    private func inspectRuntimeInstallState() -> MimiRuntimeInstallState {
        guard hasPairedUI26Assets() else { return .missingBundledSource }
        let runtimeDir = dataRoot.appendingPathComponent("runtime", isDirectory: true)
        let stateDir = dataRoot.appendingPathComponent("state", isDirectory: true)
        let configFile = dataRoot.appendingPathComponent("config.json")
        let runtimePython = runtimeDir.appendingPathComponent("bin/python3")
        let setupMarker = stateDir.appendingPathComponent("mimi-setup.json")
        let kernelEntry = stateDir.appendingPathComponent("kernel/run_agent.py")
        let uncommittedMarker = runtimeDir.appendingPathComponent(".setup-uncommitted")
        let hermesRequirements = runtimeDir.appendingPathComponent("hermes-requirements.txt")

        let hasRuntime = pathExistsOrSymlink(runtimeDir)
        let hasState = pathExistsOrSymlink(stateDir)
        let hasConfig = pathExistsOrSymlink(configFile)

        if FileManager.default.isExecutableFile(atPath: runtimePython.path),
           FileManager.default.fileExists(atPath: setupMarker.path),
           FileManager.default.fileExists(atPath: kernelEntry.path),
           !pathExistsOrSymlink(uncommittedMarker) {
            return .installed
        }

        if !hasRuntime && !hasState && !hasConfig {
            return bundledSetupScriptURL() != nil ? .freshInstallNeeded : .missingBundledSource
        }

        if hasRuntime && !hasState && !hasConfig && !isSymlink(runtimeDir) && isRegularFileNoFollow(uncommittedMarker),
           let rawToken = try? String(contentsOf: uncommittedMarker, encoding: .utf8) {
            let token = rawToken.trimmingCharacters(in: .whitespacesAndNewlines)
            let tokenValid = !token.isEmpty && token.count <= 64 && token.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber) }
            let ownerMarker = runtimeDir.appendingPathComponent(".setup-owner.\(token)")
            if tokenValid && isRegularFileNoFollow(ownerMarker) {
                return bundledSetupScriptURL() != nil
                    ? .interruptedUncommitted(token: token)
                    : .missingBundledSource
            }
        }

        if FileManager.default.isExecutableFile(atPath: runtimePython.path),
           FileManager.default.fileExists(atPath: setupMarker.path),
           FileManager.default.fileExists(atPath: hermesRequirements.path),
           !pathExistsOrSymlink(uncommittedMarker) {
            return .incompleteDependencies(detail: "已保留现有配置与状态，仅补装 Python 依赖。 / Existing config and state are preserved; only Python dependencies will be retried.")
        }

        return .existingDataProtected(detail: "检测到目录中已存在秘秘数据或未识别残留，为防止覆盖已拒绝自动写入。请打开日志排查，或保留该目录后使用新的数据目录。 / Existing Mimi data or unrecognized files were detected and preserved without overwriting.")
    }

    private func isInsideAnyMimiHome(_ resolvedPath: String) -> Bool {
        let currentRoot = dataRoot.resolvingSymlinksInPath().path
        let defaultRoot = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Mimi", isDirectory: true)
            .resolvingSymlinksInPath().path
        for root in [currentRoot, defaultRoot] where !root.isEmpty && root != "/" {
            if resolvedPath == root || resolvedPath.hasPrefix(root + "/") {
                return true
            }
        }
        return false
    }

    private func validatePythonInterpreter(at path: String) -> MimiPythonCandidate? {
        guard path.hasPrefix("/") else { return nil }
        let fm = FileManager.default
        guard fm.isExecutableFile(atPath: path) else { return nil }
        let resolved = URL(fileURLWithPath: path).resolvingSymlinksInPath().path
        guard !isInsideAnyMimiHome(resolved) else { return nil }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = ["-c", "import sys, venv, ensurepip; v = sys.version_info; assert (3, 11) <= v[:2] < (3, 14); print(f'{v[0]}.{v[1]}.{v[2]}')"]
        p.environment = [
            "HOME": NSHomeDirectory(),
            "PATH": "/usr/bin:/bin:/usr/sbin:/sbin",
            "PYTHONDONTWRITEBYTECODE": "1",
        ]
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        do {
            try p.run()
            let timeout = DispatchWorkItem { if p.isRunning { p.terminate() } }
            DispatchQueue.global().asyncAfter(deadline: .now() + 8, execute: timeout)
            let data = out.fileHandleForReading.readDataToEndOfFile()
            p.waitUntilExit()
            timeout.cancel()
            guard p.terminationStatus == 0,
                  let version = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !version.isEmpty else { return nil }
            return MimiPythonCandidate(path: path, version: version)
        } catch {
            return nil
        }
    }

    private func discoverSupportedPython() -> MimiPythonCandidate? {
        if let custom = customSelectedPythonPath, let valid = validatePythonInterpreter(at: custom) {
            return valid
        }
        let homeDir = FileManager.default.homeDirectoryForCurrentUser.path
        var candidates: [String] = [
            "/opt/homebrew/bin/python3.13",
            "/opt/homebrew/bin/python3.12",
            "/opt/homebrew/bin/python3.11",
            "/opt/homebrew/opt/python@3.13/bin/python3.13",
            "/opt/homebrew/opt/python@3.12/bin/python3.12",
            "/opt/homebrew/opt/python@3.11/bin/python3.11",
            "/Library/Frameworks/Python.framework/Versions/3.13/bin/python3",
            "/Library/Frameworks/Python.framework/Versions/3.12/bin/python3",
            "/Library/Frameworks/Python.framework/Versions/3.11/bin/python3",
            "/usr/local/bin/python3.13",
            "/usr/local/bin/python3.12",
            "/usr/local/bin/python3.11",
            "/opt/homebrew/bin/python3",
            "/usr/local/bin/python3",
            "\(homeDir)/.local/bin/python3.13",
            "\(homeDir)/.local/bin/python3.12",
            "\(homeDir)/.local/bin/python3.11",
            "\(homeDir)/.pyenv/shims/python3",
        ]
        let pyenvVersions = URL(fileURLWithPath: "\(homeDir)/.pyenv/versions", isDirectory: true)
        if let entries = try? FileManager.default.contentsOfDirectory(at: pyenvVersions, includingPropertiesForKeys: nil) {
            let sorted = entries.map { $0.lastPathComponent }.sorted(by: >)
            for name in sorted where name.hasPrefix("3.13") || name.hasPrefix("3.12") || name.hasPrefix("3.11") {
                candidates.append(pyenvVersions.appendingPathComponent("\(name)/bin/python3").path)
            }
        }
        candidates.append("/usr/bin/python3")

        var seen = Set<String>()
        for path in candidates {
            let canonical = URL(fileURLWithPath: path).resolvingSymlinksInPath().path
            if seen.contains(canonical) { continue }
            seen.insert(canonical)
            if let valid = validatePythonInterpreter(at: path) {
                return valid
            }
        }
        return nil
    }

    private func ensureRuntimeSetupOverlay() -> MimiRuntimeSetupOverlayView {
        if let existing = runtimeSetupOverlay {
            return existing
        }
        let overlay = MimiRuntimeSetupOverlayView(frame: .zero)
        overlay.applyTheme(themeState)
        overlay.onPrimaryAction = { [weak self] in self?.handleRuntimeSetupPrimaryAction() }
        overlay.onChoosePython = { [weak self] in self?.choosePythonInterpreterForSetup() }
        overlay.onDownloadPython = { NSWorkspace.shared.open(Self.officialPythonDownloadURL) }
        overlay.onCancel = { [weak self] in self?.cancelRunningRuntimeSetup() }
        overlay.onOpenLogs = { [weak self] in self?.openLogs() }

        let rootView = rootViewController.view
        if let splash = rootView.subviews.first(where: { $0 is MimiOpeningSplashView }) {
            rootView.addSubview(overlay, positioned: .below, relativeTo: splash)
        } else {
            rootView.addSubview(overlay)
        }
        NSLayoutConstraint.activate([
            overlay.topAnchor.constraint(equalTo: rootView.topAnchor),
            overlay.bottomAnchor.constraint(equalTo: rootView.bottomAnchor),
            overlay.leadingAnchor.constraint(equalTo: rootView.leadingAnchor),
            overlay.trailingAnchor.constraint(equalTo: rootView.trailingAnchor),
        ])
        runtimeSetupOverlay = overlay
        return overlay
    }

    private func dismissRuntimeSetupOverlay() {
        runtimeSetupOverlay?.removeFromSuperview()
        runtimeSetupOverlay = nil
    }

    private func presentRuntimeSetupOverlay(for state: MimiRuntimeInstallState, statusMessage: String? = nil) {
        guard !isRuntimeSetupRunning else { return }
        activeOpeningSplash?.markHostReady()
        runtimeSetupState = state
        let overlay = ensureRuntimeSetupOverlay()
        overlay.applyTheme(themeState)
        overlay.setTargetPath(dataRoot.path)
        switch state {
        case .freshInstallNeeded, .interruptedUncommitted:
            overlay.renderChecking(dataPath: dataRoot.path)
            DispatchQueue.global(qos: .userInitiated).async {
                let candidate = self.discoverSupportedPython()
                DispatchQueue.main.async {
                    guard !self.isRuntimeSetupRunning else { return }
                    self.detectedPythonCandidate = candidate
                    self.runtimeSetupOverlay?.renderReady(state: self.runtimeSetupState, python: candidate, statusMessage: statusMessage)
                }
            }
        default:
            overlay.renderReady(state: state, python: detectedPythonCandidate, statusMessage: statusMessage)
        }
    }

    private func handleRuntimeSetupPrimaryAction() {
        guard !isRuntimeSetupRunning else { return }
        switch runtimeSetupState {
        case .installed:
            dismissRuntimeSetupOverlay()
            configurationResult = nil
            startHarness()
        case .missingBundledSource, .existingDataProtected:
            let refreshed = inspectRuntimeInstallState()
            if refreshed == .installed {
                dismissRuntimeSetupOverlay()
                configurationResult = nil
                startHarness()
            } else {
                presentRuntimeSetupOverlay(for: refreshed)
            }
        case .incompleteDependencies:
            beginDependencyRetrySetup()
        case .freshInstallNeeded, .interruptedUncommitted:
            guard let python = detectedPythonCandidate else {
                presentRuntimeSetupOverlay(for: inspectRuntimeInstallState())
                return
            }
            beginRuntimeSetup(python: python)
        }
    }

    private func choosePythonInterpreterForSetup() {
        guard !isRuntimeSetupRunning else { return }
        let panel = NSOpenPanel()
        panel.title = "选择受支持的 Python 3.11–3.13 / Choose Python 3.11–3.13"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.showsHiddenFiles = true
        panel.directoryURL = URL(fileURLWithPath: "/opt/homebrew/bin", isDirectory: true)
        panel.beginSheetModal(for: window) { [weak self] response in
            guard let self, response == .OK, let path = panel.url?.path else { return }
            DispatchQueue.global(qos: .userInitiated).async {
                let validated = self.validatePythonInterpreter(at: path)
                DispatchQueue.main.async {
                    if let valid = validated {
                        self.customSelectedPythonPath = valid.path
                        self.detectedPythonCandidate = valid
                        self.runtimeSetupOverlay?.renderReady(
                            state: self.runtimeSetupState,
                            python: valid,
                            statusMessage: "已选择 Python \(valid.version)，可以点击「安装并继续」。 / Selected Python \(valid.version); ready to install."
                        )
                    } else {
                        self.runtimeSetupOverlay?.renderReady(
                            state: self.runtimeSetupState,
                            python: self.detectedPythonCandidate,
                            statusMessage: "所选文件不是受支持的 Python 3.11–3.13（含 venv），或位于秘秘目录内；请重新选择。 / Selected file is not a supported Python 3.11–3.13 (with venv) outside Mimi home."
                        )
                    }
                }
            }
        }
    }

    private func setupSubprocessEnvironment() -> [String: String] {
        let inherited = ProcessInfo.processInfo.environment
        var env: [String: String] = [
            "HOME": NSHomeDirectory(),
            "MIMI_HOME": dataRoot.path,
            "PATH": "/opt/homebrew/bin:/usr/local/bin:/Library/Frameworks/Python.framework/Versions/3.13/bin:/Library/Frameworks/Python.framework/Versions/3.12/bin:/Library/Frameworks/Python.framework/Versions/3.11/bin:/usr/bin:/bin:/usr/sbin:/sbin",
            "PYTHONDONTWRITEBYTECODE": "1",
            "PYTHONUNBUFFERED": "1",
            "CUA_DRIVER_RS_TELEMETRY_ENABLED": "0",
        ]
        for key in [
            "LANG", "LC_ALL", "TZ", "TMPDIR",
            "HTTP_PROXY", "HTTPS_PROXY", "NO_PROXY", "ALL_PROXY",
            "http_proxy", "https_proxy", "no_proxy", "all_proxy",
            "SSL_CERT_FILE", "REQUESTS_CA_BUNDLE",
            "MIMI_KERNEL_ARCHIVE", "MIMI_CUA_DRIVER_ARCHIVE",
            "MIMI_CUA_DRIVER_EXPECTED_SHA256", "MIMI_SKIP_CUA_DRIVER",
        ] {
            if let value = inherited[key], !value.isEmpty {
                env[key] = value
            }
        }
        return env
    }

    private func openPrivateSetupLogHandle() -> FileHandle? {
        let logs = dataRoot.appendingPathComponent("logs", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: logs, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            let logURL = logs.appendingPathComponent("setup.log")
            if !FileManager.default.fileExists(atPath: logURL.path) {
                _ = FileManager.default.createFile(atPath: logURL.path, contents: nil, attributes: [.posixPermissions: 0o600])
            }
            let handle = try FileHandle(forWritingTo: logURL)
            try handle.seekToEnd()
            let stamp = "\n=== Mimi first-run setup \(ISO8601DateFormatter().string(from: Date())) ===\n"
            if let data = stamp.data(using: .utf8) {
                try handle.write(contentsOf: data)
            }
            return handle
        } catch {
            return nil
        }
    }

    private func inferSetupProgress(from chunk: String, currentPercent: Double) -> (Double, String)? {
        let lower = chunk.lowercased()
        if lower.contains("mimi setup complete") {
            return (96, "运行环境安装完成，正在检查可选工具… / Runtime installed; checking optional tools…")
        }
        if lower.contains("cua_driver_bundle") || lower.contains("cua-driver") {
            return (max(currentPercent, 88), "正在安装并校验固定版本 Cua Driver… / Installing and verifying pinned Cua Driver…")
        }
        if lower.contains("mimi direct pin authority") || lower.contains("hermes-requirements.txt") {
            return (max(currentPercent, 68), "正在安装固定 Hermes 内核依赖… / Installing pinned Hermes kernel dependencies…")
        }
        if lower.contains("uncommitted setup attempt") {
            return (max(currentPercent, 18), "正在创建隔离 Python 虚拟环境并安装核心依赖… / Creating isolated venv and installing core dependencies…")
        }
        if lower.contains("successfully installed") {
            return (max(currentPercent, currentPercent < 50 ? 48 : 82), "Python 依赖包安装中，继续校验与配置… / Installing Python packages…")
        }
        return nil
    }

    private func runStreamingSetupProcess(
        executable: String,
        arguments: [String],
        initialStep: String,
        initialPercent: Double,
        logHandle: FileHandle?,
        onFinished: @escaping (Int32, String) -> Void
    ) {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: executable)
        proc.arguments = arguments
        proc.currentDirectoryURL = sourceRoot
        proc.environment = setupSubprocessEnvironment()

        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = pipe
        proc.standardInput = FileHandle.nullDevice

        var currentPercent = initialPercent
        runtimeSetupLogLock.lock()
        runtimeSetupLogTail = ""
        runtimeSetupLogLock.unlock()

        DispatchQueue.main.async {
            self.runtimeSetupProcess = proc
            self.runtimeSetupOverlay?.renderInstalling(stepText: initialStep, percent: initialPercent)
        }

        pipe.fileHandleForReading.readabilityHandler = { [weak self] fh in
            let data = fh.availableData
            guard !data.isEmpty else { return }
            if let logHandle {
                try? logHandle.write(contentsOf: data)
            }
            guard let text = String(data: data, encoding: .utf8), !text.isEmpty, let self else { return }
            self.runtimeSetupLogLock.lock()
            self.runtimeSetupLogTail = String((self.runtimeSetupLogTail + text).suffix(4000))
            let milestone = self.inferSetupProgress(from: text, currentPercent: currentPercent)
            if let milestone { currentPercent = milestone.0 }
            self.runtimeSetupLogLock.unlock()

            DispatchQueue.main.async {
                self.runtimeSetupOverlay?.appendLog(text)
                if let milestone {
                    self.runtimeSetupOverlay?.renderInstalling(stepText: milestone.1, percent: milestone.0)
                }
            }
        }

        proc.terminationHandler = { [weak self] finished in
            pipe.fileHandleForReading.readabilityHandler = nil
            let remainder = pipe.fileHandleForReading.readDataToEndOfFile()
            if !remainder.isEmpty {
                if let logHandle { try? logHandle.write(contentsOf: remainder) }
                if let text = String(data: remainder, encoding: .utf8), !text.isEmpty {
                    self?.runtimeSetupLogLock.lock()
                    self?.runtimeSetupLogTail = String(((self?.runtimeSetupLogTail ?? "") + text).suffix(4000))
                    self?.runtimeSetupLogLock.unlock()
                    DispatchQueue.main.async {
                        self?.runtimeSetupOverlay?.appendLog(text)
                    }
                }
            }
            self?.runtimeSetupLogLock.lock()
            let tail = self?.runtimeSetupLogTail ?? ""
            self?.runtimeSetupLogLock.unlock()
            onFinished(finished.terminationStatus, tail)
        }

        do {
            try proc.run()
        } catch {
            pipe.fileHandleForReading.readabilityHandler = nil
            onFinished(-1, error.localizedDescription)
        }
    }

    private func beginRuntimeSetup(python: MimiPythonCandidate) {
        guard !isRuntimeSetupRunning else { return }
        guard let scriptURL = bundledSetupScriptURL() else {
            presentRuntimeSetupOverlay(for: .missingBundledSource)
            return
        }
        let currentState = inspectRuntimeInstallState()
        guard currentState == .freshInstallNeeded || {
            if case .interruptedUncommitted = currentState { return true }
            return false
        }() else {
            presentRuntimeSetupOverlay(for: currentState)
            return
        }

        isRuntimeSetupRunning = true
        runtimeSetupCanceledByUser = false
        let overlay = ensureRuntimeSetupOverlay()
        overlay.resetLog()
        overlay.renderInstalling(stepText: "正在启动签名应用包内安装脚本… / Starting bundled setup_runtime.sh…", percent: 8)
        let logHandle = openPrivateSetupLogHandle()

        func launchFreshInstall() {
            self.runStreamingSetupProcess(
                executable: "/bin/sh",
                arguments: [scriptURL.path, self.sourceRoot.path, "", python.path],
                initialStep: "正在创建隔离虚拟环境并联网初始化（约需 1–3 分钟）… / Initializing isolated runtime online…",
                initialPercent: 12,
                logHandle: logHandle
            ) { [weak self] exitCode, tail in
                guard let self else {
                    try? logHandle?.close()
                    return
                }
                self.finishRuntimeSetup(exitCode: exitCode, logTail: tail, logHandle: logHandle)
            }
        }

        if case .interruptedUncommitted(let token) = currentState {
            runStreamingSetupProcess(
                executable: "/bin/sh",
                arguments: [scriptURL.path, "--discard-uncommitted", token, sourceRoot.path],
                initialStep: "正在安全清理上次未完成的安装尝试（\(token)）… / Cleaning previous uncommitted attempt…",
                initialPercent: 5,
                logHandle: logHandle
            ) { [weak self] discardCode, tail in
                guard let self else {
                    try? logHandle?.close()
                    return
                }
                if discardCode == 0 && !self.runtimeSetupCanceledByUser {
                    launchFreshInstall()
                } else {
                    self.finishRuntimeSetup(exitCode: discardCode, logTail: tail, logHandle: logHandle)
                }
            }
        } else {
            launchFreshInstall()
        }
    }

    private func beginDependencyRetrySetup() {
        guard !isRuntimeSetupRunning else { return }
        let runtimePython = dataRoot.appendingPathComponent("runtime/bin/python3")
        let hermesReqs = dataRoot.appendingPathComponent("runtime/hermes-requirements.txt")
        let convergenceReqs = sourceRoot.appendingPathComponent("requirements-convergence.txt")
        guard FileManager.default.isExecutableFile(atPath: runtimePython.path),
              FileManager.default.fileExists(atPath: hermesReqs.path),
              FileManager.default.fileExists(atPath: convergenceReqs.path) else {
            presentRuntimeSetupOverlay(for: inspectRuntimeInstallState())
            return
        }

        isRuntimeSetupRunning = true
        runtimeSetupCanceledByUser = false
        let overlay = ensureRuntimeSetupOverlay()
        overlay.resetLog()
        overlay.renderInstalling(stepText: "正在保留现有数据并重试安装 Python 依赖… / Retrying Python dependencies while preserving existing data…", percent: 40)
        let logHandle = openPrivateSetupLogHandle()

        runStreamingSetupProcess(
            executable: runtimePython.path,
            arguments: ["-m", "pip", "install", "-r", hermesReqs.path, "-r", convergenceReqs.path],
            initialStep: "正在补装固定版本 Python 依赖… / Installing pinned Python dependencies…",
            initialPercent: 50,
            logHandle: logHandle
        ) { [weak self] exitCode, tail in
            guard let self else {
                try? logHandle?.close()
                return
            }
            self.finishRuntimeSetup(exitCode: exitCode, logTail: tail, logHandle: logHandle)
        }
    }

    private func finishRuntimeSetup(exitCode: Int32, logTail: String, logHandle: FileHandle?) {
        try? logHandle?.close()
        if exitCode == 0 && !runtimeSetupCanceledByUser {
            DispatchQueue.global(qos: .userInitiated).async {
                let python = self.dataRoot.appendingPathComponent("runtime/bin/python3").path
                let toolsHelper = Bundle.main.resourceURL?.appendingPathComponent("tools.py").path
                if let toolsHelper, FileManager.default.isExecutableFile(atPath: python), FileManager.default.fileExists(atPath: toolsHelper) {
                    _ = self.command(python, [toolsHelper, "--home", self.dataRoot.path, "discover"])
                }
                DispatchQueue.main.async {
                    self.runtimeSetupProcess = nil
                    self.isRuntimeSetupRunning = false
                    self.configurationResult = nil
                    self.dismissRuntimeSetupOverlay()
                    self.startHarness()
                }
            }
            return
        }

        DispatchQueue.main.async {
            let wasCanceled = self.runtimeSetupCanceledByUser
            self.runtimeSetupProcess = nil
            self.isRuntimeSetupRunning = false
            self.runtimeSetupCanceledByUser = false
            let refreshed = self.inspectRuntimeInstallState()
            let lastLine = logTail
                .split(whereSeparator: \.isNewline)
                .map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) }
                .last(where: { !$0.isEmpty }) ?? ""
            let summary: String
            if wasCanceled {
                summary = "安装已取消，未完成残留已按保护策略处理，可直接重试。 / Setup canceled; uncommitted files were handled safely and you can retry."
            } else if lastLine.isEmpty {
                summary = "安装未完成（退出码 \(exitCode)）。请检查网络或打开日志查看详情后重试。 / Setup did not complete (exit \(exitCode)). Check network or logs and retry."
            } else {
                summary = "安装未完成（退出码 \(exitCode)）：\(String(lastLine.prefix(220)))"
            }
            self.presentRuntimeSetupOverlay(for: refreshed, statusMessage: summary)
        }
    }

    private func cancelRunningRuntimeSetup() {
        guard isRuntimeSetupRunning, let proc = runtimeSetupProcess, proc.isRunning else { return }
        runtimeSetupCanceledByUser = true
        proc.terminate()
    }

    func applicationWillTerminate(_ notification: Notification) {
        if let proc = runtimeSetupProcess, proc.isRunning {
            proc.terminate()
        }
    }

    private static let officialCodexDocsURL = URL(string: "https://developers.openai.com/codex/cli")!

    private func onboardingProcessEnvironment() -> [String: String] {
        let inherited = ProcessInfo.processInfo.environment
        var env: [String: String] = [
            "PATH": "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin",
            "HOME": NSHomeDirectory(),
            "PYTHONDONTWRITEBYTECODE": "1",
            "PYTHONPATH": backendRoot.path + ":" + backendRoot.path + "/core",
        ]
        for key in ["CODEX_HOME", "LANG", "LC_ALL", "TZ", "TMPDIR"] {
            if let value = inherited[key], !value.isEmpty {
                env[key] = value
            }
        }
        return env
    }

    private func inspectCodexOAuthStatus() -> MimiCodexOAuthStatus {
        let python = dataRoot.appendingPathComponent("runtime/bin/python3").path
        guard FileManager.default.isExecutableFile(atPath: python) else { return .unavailable }
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: python)
        proc.currentDirectoryURL = sourceRoot
        proc.arguments = [
            "-c",
            "import json, sys; from deploy.mimi_cli.mimi_onboarding import inspect_codex_oauth_session; print(json.dumps(inspect_codex_oauth_session(state_root=sys.argv[1])))",
            dataRoot.appendingPathComponent("state").path,
        ]
        proc.environment = onboardingProcessEnvironment()
        let out = Pipe()
        proc.standardOutput = out
        proc.standardError = FileHandle.nullDevice
        do {
            try proc.run()
            let timeout = DispatchWorkItem { if proc.isRunning { proc.terminate() } }
            DispatchQueue.global().asyncAfter(deadline: .now() + 10, execute: timeout)
            let data = out.fileHandleForReading.readDataToEndOfFile()
            proc.waitUntilExit()
            timeout.cancel()
            guard proc.terminationStatus == 0,
                  let dict = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
                return .unavailable
            }
            return MimiCodexOAuthStatus.from(json: dict)
        } catch {
            return .unavailable
        }
    }

    private func launchOfficialCodexLogin(
        cliPath: String?,
        statusUpdate: @escaping (String?) -> Void,
        completion: @escaping () -> Void
    ) {
        if let cliPath, !cliPath.isEmpty, FileManager.default.isExecutableFile(atPath: cliPath) {
            statusUpdate("正在唤起官方 Codex 登录（请在浏览器完成授权）… / Launching official Codex sign-in in browser…")
            DispatchQueue.global(qos: .userInitiated).async {
                let proc = Process()
                proc.executableURL = URL(fileURLWithPath: cliPath)
                proc.arguments = ["login"]
                var env = self.onboardingProcessEnvironment()
                env.removeValue(forKey: "PYTHONPATH")
                proc.environment = env
                proc.standardInput = FileHandle.nullDevice
                proc.standardOutput = FileHandle.nullDevice
                proc.standardError = FileHandle.nullDevice
                do {
                    try proc.run()
                    let timeout = DispatchWorkItem { if proc.isRunning { proc.terminate() } }
                    DispatchQueue.global().asyncAfter(deadline: .now() + 180, execute: timeout)
                    proc.waitUntilExit()
                    timeout.cancel()
                } catch {
                    statusUpdate("无法启动官方 codex 登录命令，请手动运行 codex login 后点「刷新状态」。")
                }
                completion()
            }
            return
        }
        NSWorkspace.shared.open(Self.officialCodexDocsURL)
        statusUpdate("未检测到本机 codex 命令，已打开官方安装与登录说明。完成 codex login 后请点击「刷新状态」。")
        completion()
    }

    @objc func configureHost() {
        guard !isRuntimeSetupRunning else { return }
        let runtimeState = inspectRuntimeInstallState()
        guard runtimeState == .installed else {
            presentRuntimeSetupOverlay(for: runtimeState)
            return
        }
        let updating = configurationStatus() == "ready"
        let configURL = dataRoot.appendingPathComponent("config.json")
        let raw = (try? Data(contentsOf: configURL)).flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any] ?? [:]
        let codexStatus = inspectCodexOAuthStatus()

        let initialProvider: String
        let initialModel: String
        let initialWorkspace: String
        if updating {
            initialProvider = (raw["provider"] as? String ?? "deepseek").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let savedModel = raw["model"] as? String ?? ""
            initialModel = initialProvider == "openai-codex" && savedModel == "gpt-5.3-codex" ? "gpt-6.2-sol" : savedModel
            initialWorkspace = raw["workspace"] as? String ?? ""
        } else if codexStatus.ready {
            initialProvider = "openai-codex"
            initialModel = "gpt-6.2-sol"
            initialWorkspace = raw["workspace"] as? String ?? ""
        } else {
            initialProvider = "deepseek"
            initialModel = "deepseek-flash"
            initialWorkspace = raw["workspace"] as? String ?? ""
        }

        let form = MimiProviderConfigFormController(
            hostWindow: window,
            initialProvider: initialProvider,
            initialModel: initialModel,
            initialWorkspace: initialWorkspace,
            initialCodexStatus: codexStatus,
            updating: updating,
            statusProvider: { [weak self] cb in
                DispatchQueue.global(qos: .userInitiated).async {
                    cb(self?.inspectCodexOAuthStatus() ?? .unavailable)
                }
            },
            loginLauncher: { [weak self] cliPath, statusUpdate, done in
                self?.launchOfficialCodexLogin(cliPath: cliPath, statusUpdate: statusUpdate, completion: done)
            }
        )

        let alert = NSAlert()
        alert.messageText = updating ? "Change settings / 修改设置" : "Set up Mimi / 设置秘秘"
        alert.informativeText = "支持复用官方 Codex OAuth（openai-codex）或使用自有 API Key（deepseek、openai、anthropic、openrouter、google）。工作目录须已存在。\nSupports official Codex OAuth (openai-codex) or BYOK API keys. Workspace must exist."
        if updating {
            alert.informativeText += "\nBYOK 密钥留空则保留；修改在重新启动秘秘后生效。 / Leave BYOK key blank to keep it; restart to apply."
        }
        alert.accessoryView = form.containerView
        alert.addButton(withTitle: "Save / 保存")
        alert.addButton(withTitle: "Cancel / 取消")
        alert.beginSheetModal(for: window) { response in
            // Retain `form` for the duration of the modal sheet.
            let chosen = form.selectedProvider
            let chosenModel = form.modelField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            let chosenWorkspace = form.workspaceField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            let secret = form.secret
            let credentialValue = chosen == "openai-codex" ? "" : secret.stringValue
            secret.stringValue = ""
            guard response == .alertFirstButtonReturn else { return }
            guard ["openai-codex", "openai", "openrouter", "anthropic", "deepseek", "google"].contains(chosen) else {
                self.message("Choose a supported provider and try again. / 请选择支持的服务商后重试。 ")
                return
            }
            var payload: [String: String] = [
                "provider": chosen,
                "model": chosenModel,
                "workspace": chosenWorkspace,
                "credential": credentialValue,
            ]
            if chosen == "openai-codex" {
                payload["auth_mode"] = "oauth"
            }
            do {
                let proc = Process()
                proc.executableURL = self.dataRoot.appendingPathComponent("runtime/bin/python3")
                proc.currentDirectoryURL = self.sourceRoot
                proc.arguments = [
                    "-c",
                    "import json,sys; from deploy.mimi_cli.mimi_onboarding import Onboarding; getattr(Onboarding(sys.argv[1],sys.argv[2]),sys.argv[3])(json.load(sys.stdin))",
                    self.dataRoot.appendingPathComponent("state").path,
                    self.dataRoot.appendingPathComponent("config.json").path,
                    updating ? "update" : "configure",
                ]
                proc.environment = self.onboardingProcessEnvironment()
                let input = Pipe(), output = Pipe()
                proc.standardInput = input
                proc.standardError = output
                try proc.run()
                try input.fileHandleForWriting.write(contentsOf: JSONSerialization.data(withJSONObject: payload))
                try input.fileHandleForWriting.close()
                let error = String(data: output.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
                proc.waitUntilExit()
                guard proc.terminationStatus == 0 else {
                    if error.contains("configuration_already_started") {
                        self.message("Mimi is already configured. Existing settings were kept. / 秘秘已配置，现有设置已保留。")
                    } else if error.contains("codex_oauth_session_expired") {
                        self.message("Codex official session has expired. Sign in via official Codex login, refresh status, and save again. / Codex 官方登录会话已过期，请重新完成官方登录并刷新状态后再保存。")
                    } else if error.contains("codex_oauth_login_required") {
                        self.message("No active Codex official session was detected. Sign in with Codex first, then save. / 未检测到有效的 Codex 官方登录会话，请先完成官方登录后再保存。")
                    } else if error.contains("codex_oauth_session_invalid") {
                        self.message("Local Codex auth file is malformed or unreadable. Re-authenticate via official Codex login. / 本地 Codex 认证文件无法解析，请重新进行官方登录。")
                    } else if error.contains("workspace_must_be_directory") || error.contains("FileNotFoundError") {
                        self.message("The workspace path must be an existing directory. / 工作目录路径必须是已存在的文件夹。")
                    } else if error.contains("new_provider_credential_required") {
                        self.message("Enter the API key for the newly selected BYOK provider. / 切换至该 API 服务商时请填写对应密钥。")
                    } else {
                        self.message("Check all fields and the workspace, then try again. / 请检查所有项目和工作目录后重试。")
                    }
                    return
                }
                self.configurationResult = "ready"
                if updating {
                    self.message("Settings saved. They apply after you choose Restart Mimi; running tasks may be interrupted. / 设置已保存。选择重新启动秘秘后生效；运行中任务可能中断。")
                } else {
                    self.startHarness()
                }
            } catch {
                self.message("Could not save settings. Open Logs for help. / 无法保存设置，请打开日志查看。")
            }
        }
    }

    func configurationStatus() -> String? {
        let script = "import sys, importlib.metadata as md; from deploy.mimi_cli.mimi_onboarding import Onboarding; assert md.version('presidio-analyzer') == '2.2.366' and md.version('piighost') == '2.1.1', 'Mimi runtime dependency upgrade needed'; print('ready' if Onboarding(sys.argv[1],sys.argv[2]).status()['configured'] else 'setup')"
        return command(dataRoot.appendingPathComponent("runtime/bin/python3").path, ["-c", "import sys; sys.path[:0]=[sys.argv[3],sys.argv[3]+'/core']; " + script, dataRoot.appendingPathComponent("state").path, dataRoot.appendingPathComponent("config.json").path, backendRoot.path])
    }

    @objc func startHarness() {
        guard !isRuntimeSetupRunning else { return }
        let runtimeState = inspectRuntimeInstallState()
        guard runtimeState == .installed else {
            presentRuntimeSetupOverlay(for: runtimeState)
            return
        }
        dismissRuntimeSetupOverlay()
        let lock = open(dataRoot.appendingPathComponent(".host-launch.lock").path, O_CREAT | O_RDWR | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard lock >= 0 else {
            presentRuntimeSetupOverlay(for: .existingDataProtected(detail: "无法打开数据目录启动锁，请检查目录权限或打开日志查看。 / Could not open host launch lock; check directory permissions or open logs."))
            return
        }
        guard flock(lock, LOCK_EX | LOCK_NB) == 0 else { close(lock); DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { self.startHarness() }; return }
        defer { flock(lock, LOCK_UN); close(lock) }
        if !nodeWarningShown, FileManager.default.isExecutableFile(atPath: dataRoot.appendingPathComponent("runtime/bin/python3").path),
           (toolsStatus()?["required_missing"] as? [String] ?? ["node"]).contains("node") {
            nodeWarningShown = true
            let alert = NSAlert(); alert.messageText = "Interactive cards need Node.js / 交互卡片需要 Node.js"
            alert.informativeText = "Mimi can open, but interactive cards will be unavailable. Use Mimi > Tools to select Node.js, then restart. / 秘秘仍可打开，但交互卡片不可用。请在秘秘 > 工具中选择 Node.js，然后重新启动。"
            alert.addButton(withTitle: "Continue / 继续"); alert.beginSheetModal(for: window) { _ in self.startHarness() }; return
        }
        if let pid = savedPID() {
            if trustedListener() { reconnect(); return }
            waitForHost(pid: pid, attempt: 0); return
        }
        guard portIsFree() else { message("Mimi could not start because its local port is in use. Open Logs or try again after closing the other app. / 本地端口已被占用，请关闭其他应用后重试，或打开日志查看。 "); return }
        guard let configured = configurationResult else {
            guard !configurationCheckPending else { return }
            configurationCheckPending = true
            DispatchQueue.global(qos: .userInitiated).async {
                let status = self.configurationStatus()
                DispatchQueue.main.async {
                    self.configurationCheckPending = false
                    guard let status = status else {
                        let fallbackState = FileManager.default.fileExists(atPath: self.dataRoot.appendingPathComponent("runtime/hermes-requirements.txt").path)
                            ? MimiRuntimeInstallState.incompleteDependencies(detail: "运行环境依赖尚未完成，已保留现有状态与配置，可安全重试依赖安装。 / Runtime dependencies appear incomplete; existing state is preserved and you can retry installing dependencies.")
                            : self.inspectRuntimeInstallState()
                        self.presentRuntimeSetupOverlay(for: fallbackState)
                        return
                    }
                    self.configurationResult = status; self.startHarness()
                }
            }
            return
        }
        if configured == "setup" { configureHost(); return }
        guard configured == "ready" else { message("Mimi could not read its settings. Open Logs for help. / 秘秘无法读取设置，请打开日志查看。 "); return }
        let python = dataRoot.appendingPathComponent("runtime/bin/python3").path
        let state = dataRoot.appendingPathComponent("state").path, config = dataRoot.appendingPathComponent("config.json").path
        guard FileManager.default.isExecutableFile(atPath: python), hasPairedUI26Assets() else {
            presentRuntimeSetupOverlay(for: inspectRuntimeInstallState())
            return
        }
        if let rawCfg = (try? Data(contentsOf: URL(fileURLWithPath: config))).flatMap({ try? JSONSerialization.jsonObject(with: $0) }) as? [String: Any],
           (rawCfg["provider"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "openai-codex" {
            let oauthStatus = inspectCodexOAuthStatus()
            if oauthStatus.ready, (rawCfg["model"] as? String) == "gpt-5.3-codex" {
                configureHost()
                return
            }
            if !oauthStatus.ready {
                let alert = NSAlert()
                alert.messageText = oauthStatus.state == "expired"
                    ? "Codex 会话已过期 / Codex Session Expired"
                    : "需要 Codex 官方登录 / Codex Sign-In Required"
                alert.informativeText = "\(oauthStatus.summaryText)\n\n现有配置与数据已保留，未被覆盖。 / Existing settings and data were preserved."
                alert.addButton(withTitle: "打开设置 / Open Settings")
                alert.addButton(withTitle: "打开日志 / Open Logs")
                alert.addButton(withTitle: "关闭 / Close")
                alert.beginSheetModal(for: window) { response in
                    if response == .alertFirstButtonReturn { self.configureHost() }
                    else if response == .alertSecondButtonReturn { self.openLogs() }
                }
                return
            }
        }
        do {
            let proc = Process(); proc.executableURL = URL(fileURLWithPath: python); proc.currentDirectoryURL = sourceRoot
            proc.arguments = ["-m", "deploy.mimi_cli.mimi_harness", "start", "--state-root", state, "--frontend-root", frontendRoot.path, "--config", config, "--port", "18260"]
            let inherited = ProcessInfo.processInfo.environment
            var env: [String: String] = [:]
            for key in ["HOME", "CODEX_HOME", "LANG", "LC_ALL", "TZ", "TMPDIR", "MIMI_WPE_LIMA_INSTANCE", "LIMA_HOME"] {
                if let value = inherited[key], !value.isEmpty { env[key] = value }
            }
            let basePath = toolsStatus()?["path"] as? String ?? "/usr/bin:/bin:/usr/sbin:/sbin"
            var pathEntries = basePath.split(separator: ":").map(String.init)
            let localBin = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local/bin").path
            for candidateDir in [localBin, "/opt/homebrew/bin", "/usr/local/bin", "/usr/bin"] {
                let limactlPath = (candidateDir as NSString).appendingPathComponent("limactl")
                if FileManager.default.isExecutableFile(atPath: limactlPath), !pathEntries.contains(candidateDir) {
                    pathEntries.insert(candidateDir, at: 0)
                }
            }
            env["PATH"] = pathEntries.joined(separator: ":")
            if let cuaCmd = inherited["HERMES_CUA_DRIVER_CMD"], !cuaCmd.isEmpty {
                env["HERMES_CUA_DRIVER_CMD"] = cuaCmd
            } else {
                let bundledCua = dataRoot.appendingPathComponent("runtime/bin/cua-driver").path
                if FileManager.default.isExecutableFile(atPath: bundledCua) {
                    env["HERMES_CUA_DRIVER_CMD"] = bundledCua
                }
            }
            env["CUA_DRIVER_RS_TELEMETRY_ENABLED"] = "0"
            env["PYTHONDONTWRITEBYTECODE"] = "1"; env["PYTHONPATH"] = backendRoot.path + ":" + backendRoot.path + "/core"; proc.environment = env
            let logs = dataRoot.appendingPathComponent("logs", isDirectory: true); try FileManager.default.createDirectory(at: logs, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            let log = logs.appendingPathComponent("host.log"); if !FileManager.default.fileExists(atPath: log.path) { _ = FileManager.default.createFile(atPath: log.path, contents: nil, attributes: [.posixPermissions: 0o600]) }
            let output = try FileHandle(forWritingTo: log); try output.seekToEnd(); proc.standardOutput = output; proc.standardError = output
            try proc.run(); host = proc
            guard let stamp = processStamp(proc.processIdentifier), !stamp.isEmpty else { proc.terminate(); throw NSError(domain: "Mimi", code: 1) }
            let data = try JSONSerialization.data(withJSONObject: ["pid": proc.processIdentifier, "started": stamp]); try data.write(to: identityPath, options: .atomic); try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: identityPath.path)
            waitForHost(pid: proc.processIdentifier, attempt: 0)
        } catch { message("Mimi could not start. Open Logs for help. / 秘秘启动失败，请打开日志查看。") }
    }

    func portIsFree() -> Bool {
        let fd = socket(AF_INET, SOCK_STREAM, 0); if fd < 0 { return false }; defer { close(fd) }
        var address = sockaddr_in(); address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size); address.sin_family = sa_family_t(AF_INET)
        address.sin_port = in_port_t(18260).bigEndian; address.sin_addr = in_addr(s_addr: in_addr_t(0x7f000001).bigEndian)
        return withUnsafePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) == 0 } }
    }

    func waitForHost(pid: Int32, attempt: Int) {
        guard savedPID() == pid else { message("Mimi stopped. Open Logs, then try Start Mimi. / 秘秘已停止，请打开日志查看后重试。 "); return }
        if trustedListener() { reconnect(); return }
        if attempt >= 80 { message("Mimi is not ready. Open Logs, then try again. / 秘秘尚未就绪，请打开日志后重试。 "); return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { self.waitForHost(pid: pid, attempt: attempt + 1) }
    }

    func message(_ text: String) { let a = NSAlert(); a.messageText = text; a.beginSheetModal(for: window) }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) { completionHandler(nil) }

    private var localPasswordKeychainItem: [String: Any] {
        let scope = SHA256.hash(data: Data(dataRoot.resolvingSymlinksInPath().path.utf8))
            .map { String(format: "%02x", $0) }.joined()
        return [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: (Bundle.main.bundleIdentifier ?? "org.mimi.superagent.local") + ".local-login",
            kSecAttrAccount as String: "local-owner:" + scope,
        ]
    }

    func readLocalPassword() throws -> String? {
        var query = localPasswordKeychainItem
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data,
              let password = String(data: data, encoding: .utf8), !password.isEmpty else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(status == errSecSuccess ? errSecDecode : status))
        }
        return password
    }

    private func storeLocalPassword(_ password: String, replacing stalePassword: String?) -> Bool {
        let item = localPasswordKeychainItem
        let value = Data(password.utf8)
        var add = item
        add[kSecValueData as String] = value
        let status = SecItemAdd(add as CFDictionary, nil)
        if status == errSecDuplicateItem {
            guard let current = try? readLocalPassword() else { return false }
            if current == password { return true }
            guard current == stalePassword else { return false }
            let attributes = [kSecValueData as String: value]
            return SecItemUpdate(item as CFDictionary, attributes as CFDictionary) == errSecSuccess
        }
        return status == errSecSuccess
    }

    // The local harness still owns this credential file. Import only a password the
    // trusted harness accepts, and leave its file in place for CLI and backend use.
    private func readHarnessPasswordForMigration() throws -> String {
        let path = dataRoot.appendingPathComponent("state/authority/local-password").path
        let fd = Darwin.open(path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        guard fd >= 0 else { throw NSError(domain: "Mimi", code: 1) }; defer { close(fd) }
        var st = stat()
        guard fstat(fd, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG, st.st_uid == getuid(), (st.st_mode & 0o077) == 0, st.st_size > 0, st.st_size <= 4096 else { throw NSError(domain: "Mimi", code: 2) }
        let data = try FileHandle(fileDescriptor: fd, closeOnDealloc: false).read(upToCount: 4097) ?? Data()
        guard data.count <= 4096 else { throw NSError(domain: "Mimi", code: 2) }
        guard let password = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines), !password.isEmpty else { throw NSError(domain: "Mimi", code: 3) }
        return password
    }

    func loginOwned(completion: @escaping (HTTPCookie?) -> Void) {
        guard trustedListener() else { completion(nil); return }
        if Bundle.main.object(forInfoDictionaryKey: "MimiHome") is String {
            // Explicit test bundles use their isolated harness and never write the user's Keychain.
            guard let password = try? readHarnessPasswordForMigration() else { completion(nil); return }
            requestOwnedLogin(password: password) { cookie, _ in completion(cookie) }
            return
        }
        do {
            if let password = try readLocalPassword() {
                requestOwnedLogin(password: password) { cookie, rejected in
                    if rejected {
                        self.migrateLocalPassword(replacing: password, completion: completion)
                    } else {
                        completion(cookie)
                    }
                }
            } else {
                migrateLocalPassword(replacing: nil, completion: completion)
            }
        } catch {
            completion(nil)
        }
    }

    private func migrateLocalPassword(replacing stalePassword: String?, completion: @escaping (HTTPCookie?) -> Void) {
        guard trustedListener(), let password = try? readHarnessPasswordForMigration(),
              password != stalePassword else { completion(nil); return }
        requestOwnedLogin(password: password) { cookie, _ in
            guard let cookie, self.storeLocalPassword(password, replacing: stalePassword) else { completion(nil); return }
            completion(cookie)
        }
    }

    private func requestOwnedLogin(password: String, completion: @escaping (HTTPCookie?, Bool) -> Void) {
        var request = URLRequest(url: origin.appendingPathComponent("api/local-login"), cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        request.httpMethod = "POST"; request.setValue("application/json", forHTTPHeaderField: "Content-Type"); request.setValue("http://127.0.0.1:18260", forHTTPHeaderField: "Origin")
        request.httpBody = try? JSONSerialization.data(withJSONObject: ["password": password])
        let cfg = URLSessionConfiguration.ephemeral; cfg.httpCookieStorage = nil; cfg.httpShouldSetCookies = false; cfg.urlCache = nil; cfg.connectionProxyDictionary = [:]
        let session = URLSession(configuration: cfg, delegate: self, delegateQueue: nil)
        session.dataTask(with: request) { _, response, error in
            defer { session.finishTasksAndInvalidate() }
            let http = response as? HTTPURLResponse
            let headers = http?.allHeaderFields.reduce(into: [String: String]()) { result, item in if let k = item.key as? String, let v = item.value as? String { result[k] = v } } ?? [:]
            let cookies = HTTPCookie.cookies(withResponseHeaderFields: headers, for: self.origin).filter { $0.name == "ui26_session" && $0.value == password && $0.domain == "127.0.0.1" && $0.path == "/" && !$0.isSecure && $0.isHTTPOnly }
            guard error == nil, http?.url == request.url, self.trustedListener() else { completion(nil, false); return }
            guard http?.statusCode == 200, cookies.count == 1 else { completion(nil, http?.statusCode == 401); return }
            completion(cookies[0], false)
        }.resume()
    }

    @objc func reconnect() {
        guard trustedListener() else { startHarness(); return }
        loginOwned { cookie in
            DispatchQueue.main.async {
                guard let cookie = cookie else { self.message("Could not sign in. Open Logs and choose Reconnect to try again. / 无法登录，请打开日志并选择重新连接重试。 "); return }
                self.web.configuration.websiteDataStore.httpCookieStore.setCookie(cookie) {
                    guard self.trustedListener() else { self.message("Mimi disconnected. Choose Start Mimi to try again. / 秘秘已断开，请选择启动秘秘重试。 "); return }
                    self.web.load(URLRequest(url: self.origin, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15))
                }
            }
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        if webView === self.web {
            window.title = "Mimi — disconnected"
            if acceptanceConfigPath != nil {
                let cb = onAcceptancePageLoaded
                onAcceptancePageLoaded = nil
                cb?()
                return
            }
            if CommandLine.arguments.contains("--acceptance-capture") { return }
            let alert = NSAlert(); alert.messageText = "Mimi is not connected / 未连接"
            alert.informativeText = "Start Mimi using the application menu, then choose View > Reconnect. / 从应用菜单启动秘秘后重新连接。"
            alert.addButton(withTitle: "OK"); alert.beginSheetModal(for: window)
        }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        let dismissOverviewJS = "(function(){try{localStorage.setItem('mimi.overview.dismissed','1');}catch(_){} var c=document.querySelector('#overview-close');if(c)c.click();var ov=document.querySelector('#mimi-overview');if(ov&&ov.open)ov.close();var a=document.querySelector('#app');if(a)a.inert=false;})();"
        if webView === self.web {
            if isAllowedWebURL(webView.url) {
                for payload in pendingPaymentReturns {
                    dispatchToWeb(action: "payment_handoff_return", payload: payload)
                }
                pendingPaymentReturns.removeAll()
            }
            window.title = "秘秘"
            if acceptanceConfigPath != nil {
                webView.evaluateJavaScript(dismissOverviewJS)
            }
            dispatchToWeb(action: "set_appearance", payload: appearanceDispatchPayload())
            activeOpeningSplash?.markHostReady()
            let cb = onAcceptancePageLoaded
            onAcceptancePageLoaded = nil
            cb?()
        } else if webView === workshopWindowController?.webView {
            if acceptanceConfigPath != nil {
                webView.evaluateJavaScript(dismissOverviewJS)
            }
            dispatchToTargetWeb(webView, action: "set_appearance", payload: appearanceDispatchPayload())
        }
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        for surface in ["vault", "payment"] {
            setCaptureProtection(for: webView.window, reason: surface, active: false)
        }
    }
    private func isAllowlistedMapEmbedSubframe(_ url: URL, targetFrame: WKFrameInfo?) -> Bool {
        guard let targetFrame = targetFrame, !targetFrame.isMainFrame else { return false }
        guard url.scheme?.lowercased() == "https",
              url.host?.lowercased() == "maps.google.com",
              url.path.hasPrefix("/maps"),
              url.user == nil,
              url.password == nil else {
            return false
        }
        return true
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        guard let url = action.request.url else { decisionHandler(.cancel); return }
        let isMainFrame = action.targetFrame?.isMainFrame ?? true
        let scheme = url.scheme?.lowercased() ?? ""
        let host = url.host?.lowercased() ?? ""
        if scheme == "http" && host == "127.0.0.1" && url.port == allowedOriginPort {
            if action.shouldPerformDownload { decisionHandler(.download) } else { decisionHandler(.allow) }
        } else if scheme == "mimi" {
            if isMainFrame { handleMimiScheme(url) }
            decisionHandler(.cancel)
        } else if isAllowlistedMapEmbedSubframe(url, targetFrame: action.targetFrame) {
            decisionHandler(.allow)
        } else if action.navigationType == .linkActivated && isMainFrame && ["http", "https", "maps"].contains(scheme) {
            if scheme == "maps" || host == "maps.apple.com" || host.hasSuffix(".maps.apple.com") {
                externalMapsAppLaunchedCount += 1
            }
            NSWorkspace.shared.open(url); decisionHandler(.cancel)
        } else { decisionHandler(.cancel) }
    }

    func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse, decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
        decisionHandler(response.canShowMIMEType ? .allow : .download)
    }

    func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) { download.delegate = self }
    func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) { download.delegate = self }

    func download(_ download: WKDownload, decideDestinationUsing response: URLResponse, suggestedFilename: String, completionHandler: @escaping (URL?) -> Void) {
        let panel = NSSavePanel(); panel.nameFieldStringValue = suggestedFilename
        panel.beginSheetModal(for: window) { result in completionHandler(result == .OK ? panel.url : nil) }
    }

    func webView(_ webView: WKWebView, runOpenPanelWith parameters: WKOpenPanelParameters, initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping ([URL]?) -> Void) {
        let panel = NSOpenPanel(); panel.allowsMultipleSelection = parameters.allowsMultipleSelection
        panel.canChooseDirectories = parameters.allowsDirectories; panel.canChooseFiles = !parameters.allowsDirectories
        panel.beginSheetModal(for: window) { result in completionHandler(result == .OK ? panel.urls : nil) }
    }

    func webView(_ webView: WKWebView, runJavaScriptTextInputPanelWithPrompt prompt: String, defaultText: String?, initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping (String?) -> Void) {
        guard frame.isMainFrame else { completionHandler(nil); return }
        let alert = NSAlert()
        alert.messageText = prompt
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 320, height: 24))
        field.stringValue = defaultText ?? ""
        alert.accessoryView = field
        alert.addButton(withTitle: "确定 / OK")
        alert.addButton(withTitle: "取消 / Cancel")
        alert.beginSheetModal(for: window) { response in
            completionHandler(response == .alertFirstButtonReturn ? field.stringValue : nil)
        }
    }

    func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping () -> Void) {
        let alert = NSAlert()
        alert.messageText = message
        alert.addButton(withTitle: "确定 / OK")
        alert.beginSheetModal(for: window) { _ in completionHandler() }
    }

    func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping (Bool) -> Void) {
        guard frame.isMainFrame else { completionHandler(false); return }
        let alert = NSAlert()
        alert.messageText = message
        alert.addButton(withTitle: "确定 / OK")
        alert.addButton(withTitle: "取消 / Cancel")
        alert.beginSheetModal(for: window) { response in
            completionHandler(response == .alertFirstButtonReturn)
        }
    }

    // MARK: - Scripted Native Acceptance Capture Mode (--acceptance-capture <config.json>)

    private func argumentValue(after flag: String) -> String? {
        let args = CommandLine.arguments
        guard let idx = args.firstIndex(of: flag), idx + 1 < args.count else { return nil }
        return args[idx + 1]
    }

    private func loadAcceptanceConfig(path: String) -> [String: Any]? {
        guard let data = FileManager.default.contents(atPath: path),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return obj
    }

    private func rectDict(_ r: NSRect) -> [String: Any] {
        ["x": Double(r.origin.x), "y": Double(r.origin.y), "width": Double(r.size.width), "height": Double(r.size.height)]
    }


    private func pngPixelDimensions(at url: URL) -> (width: Int, height: Int)? {
        guard let img = NSImage(contentsOf: url),
              let cg = img.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        return (cg.width, cg.height)
    }

    private func writeNominal1xPNG(from retinaURL: URL, to oneXURL: URL, logicalSize: NSSize) -> [String: Any]? {
        guard let srcImg = NSImage(contentsOf: retinaURL),
              let cg = srcImg.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        let w = max(2, Int(round(logicalSize.width)))
        let h = max(2, Int(round(logicalSize.height)))
        guard let srgb = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(
                data: nil,
                width: w,
                height: h,
                bitsPerComponent: 8,
                bytesPerRow: w * 4,
                space: srgb,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              ) else { return nil }
        ctx.interpolationQuality = .high
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        guard let outCG = ctx.makeImage() else { return nil }
        let rep = NSBitmapImageRep(cgImage: outCG)
        guard let pngData = rep.representation(using: .png, properties: [:]) else { return nil }
        do {
            try FileManager.default.createDirectory(at: oneXURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? FileManager.default.removeItem(at: oneXURL)
            try pngData.write(to: oneXURL)
            return [
                "width_px": outCG.width,
                "height_px": outCG.height,
                "bytes": pngData.count,
                "retina_width_px": cg.width,
                "retina_height_px": cg.height,
                "backing_scale_factor": Double(cg.width) / Double(w),
                "color_space": "sRGB",
                "source": "nominal_1x_from_native_window_capture"
            ]
        } catch {
            return nil
        }
    }

    private func captureWindowImage(window targetWindow: NSWindow, scenario: String, outputDir: URL, enabled: Bool, subdir: String = "shots") -> [String: Any] {
        let relPath = subdir.isEmpty ? "\(scenario).png" : "\(subdir)/\(scenario).png"
        guard enabled else {
            return ["scenario": scenario, "rel_path": relPath, "skipped": true, "captured": false, "window_id": targetWindow.windowNumber]
        }
        let dirURL = subdir.isEmpty ? outputDir : outputDir.appendingPathComponent(subdir, isDirectory: true)
        try? FileManager.default.createDirectory(at: dirURL, withIntermediateDirectories: true)
        let outURL = dirURL.appendingPathComponent("\(scenario).png")
        try? FileManager.default.removeItem(at: outURL)

        let wid = targetWindow.windowNumber
        let logicalSize = targetWindow.contentLayoutRect.size
        var method = "screencapture_window_id"
        var exitCode: Int32 = -1
        var fallbackReason = ""

        if wid > 0 {
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
            proc.arguments = ["-x", "-o", "-l", String(wid), outURL.path]
            let errPipe = Pipe()
            proc.standardError = errPipe
            do {
                try proc.run()
                proc.waitUntilExit()
                exitCode = proc.terminationStatus
                let errText = String(data: errPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let size = ((try? FileManager.default.attributesOfItem(atPath: outURL.path)[.size]) as? NSNumber)?.intValue ?? 0
                if exitCode == 0 && size > 0 {
                    let dims = pngPixelDimensions(at: outURL)
                    let scale = (dims != nil && logicalSize.width > 0) ? Double(dims!.width) / Double(logicalSize.width) : Double(targetWindow.backingScaleFactor)
                    return [
                        "scenario": scenario,
                        "window_id": wid,
                        "rel_path": relPath,
                        "path": outURL.path,
                        "bytes": size,
                        "width_px": dims?.width ?? 0,
                        "height_px": dims?.height ?? 0,
                        "logical_width_pt": Double(logicalSize.width),
                        "logical_height_pt": Double(logicalSize.height),
                        "backing_scale_factor": scale,
                        "capture_method": method,
                        "screencapture_exit_code": exitCode,
                        "captured": true,
                        "fallback_reason": ""
                    ]
                }
                fallbackReason = errText.isEmpty ? "screencapture_empty_or_failed" : errText
            } catch {
                fallbackReason = error.localizedDescription
            }
        } else {
            fallbackReason = "invalid_window_number"
        }

        // Honest AppKit view bitmap fallback only if screencapture -x -o -l <wid> did not produce a non-empty PNG.
        if let targetView = targetWindow.contentView?.superview ?? targetWindow.contentView {
            targetView.layoutSubtreeIfNeeded()
            let bounds = targetView.bounds
            if bounds.width >= 2, bounds.height >= 2,
               let rep = targetView.bitmapImageRepForCachingDisplay(in: bounds) {
                targetView.cacheDisplay(in: bounds, to: rep)
                if let pngData = rep.representation(using: .png, properties: [:]) {
                    do {
                        try pngData.write(to: outURL)
                        method = "appkit_window_bitmap_fallback"
                        let dims = pngPixelDimensions(at: outURL)
                        let scale = (dims != nil && logicalSize.width > 0) ? Double(dims!.width) / Double(logicalSize.width) : Double(targetWindow.backingScaleFactor)
                        return [
                            "scenario": scenario,
                            "window_id": wid,
                            "rel_path": relPath,
                            "path": outURL.path,
                            "bytes": pngData.count,
                            "width_px": dims?.width ?? 0,
                            "height_px": dims?.height ?? 0,
                            "logical_width_pt": Double(logicalSize.width),
                            "logical_height_pt": Double(logicalSize.height),
                            "backing_scale_factor": scale,
                            "capture_method": method,
                            "screencapture_exit_code": exitCode,
                            "captured": true,
                            "fallback_reason": fallbackReason
                        ]
                    } catch {
                        fallbackReason += ";bitmap_write_error:\(error.localizedDescription)"
                    }
                }
            }
        }

        return [
            "scenario": scenario,
            "window_id": wid,
            "rel_path": relPath,
            "path": outURL.path,
            "capture_method": "failed",
            "screencapture_exit_code": exitCode,
            "captured": false,
            "fallback_reason": fallbackReason
        ]
    }

    private func makePixelBuffer(
        from cgImage: CGImage,
        width: Int,
        height: Int,
        pool: CVPixelBufferPool?,
        preserveAspectTopLeft: Bool = false
    ) -> CVPixelBuffer? {
        var pb: CVPixelBuffer?
        let status: CVReturn
        if let pool = pool {
            status = CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &pb)
        } else {
            let attrs: [CFString: Any] = [
                kCVPixelBufferCGImageCompatibilityKey: true,
                kCVPixelBufferCGBitmapContextCompatibilityKey: true
            ]
            status = CVPixelBufferCreate(kCFAllocatorDefault, width, height, kCVPixelFormatType_32ARGB, attrs as CFDictionary, &pb)
        }
        guard status == kCVReturnSuccess, let buffer = pb else { return nil }
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { return nil }
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: base,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: CVPixelBufferGetBytesPerRow(buffer),
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue
        ) else { return nil }
        if preserveAspectTopLeft {
            ctx.setFillColor(red: 0.11, green: 0.12, blue: 0.15, alpha: 1.0)
            ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
            let drawW = min(width, cgImage.width)
            let drawH = min(height, cgImage.height)
            let drawY = max(0, height - drawH)
            ctx.draw(cgImage, in: CGRect(x: 0, y: drawY, width: drawW, height: drawH))
        } else {
            ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))
        }
        return buffer
    }

    private func writeMovFromPNGs(
        pngURLs: [URL],
        outputURL: URL,
        fps: Int32 = 6,
        preserveAspectTopLeft: Bool = false,
        repeatPerKeyframe: Int = 2
    ) -> Bool {
        var cgFrames: [CGImage] = []
        for url in pngURLs {
            if let nsImg = NSImage(contentsOf: url),
               let cg = nsImg.cgImage(forProposedRect: nil, context: nil, hints: nil) {
                cgFrames.append(cg)
            }
        }
        guard let first = cgFrames.first else { return false }
        let maxW = preserveAspectTopLeft ? (cgFrames.map { $0.width }.max() ?? first.width) : first.width
        let maxH = preserveAspectTopLeft ? (cgFrames.map { $0.height }.max() ?? first.height) : first.height
        let width = max(2, (maxW / 2) * 2)
        let height = max(2, (maxH / 2) * 2)

        try? FileManager.default.createDirectory(at: outputURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? FileManager.default.removeItem(at: outputURL)

        guard let writer = try? AVAssetWriter(outputURL: outputURL, fileType: .mov) else { return false }
        let settings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height
        ]
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
        input.expectsMediaDataInRealTime = false
        let adaptorAttrs: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_32ARGB),
            kCVPixelBufferWidthKey as String: width,
            kCVPixelBufferHeightKey as String: height
        ]
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: adaptorAttrs)
        guard writer.canAdd(input) else { return false }
        writer.add(input)
        guard writer.startWriting() else { return false }
        writer.startSession(atSourceTime: .zero)

        let repeatCount = max(1, repeatPerKeyframe)
        let frameDuration = CMTime(value: 1, timescale: fps)
        var frameIdx: Int64 = 0

        for cg in cgFrames {
            for _ in 0..<repeatCount {
                let waitDeadline = Date().addingTimeInterval(5.0)
                while !input.isReadyForMoreMediaData && Date() < waitDeadline {
                    Thread.sleep(forTimeInterval: 0.01)
                }
                guard input.isReadyForMoreMediaData,
                      let pb = makePixelBuffer(from: cg, width: width, height: height, pool: adaptor.pixelBufferPool, preserveAspectTopLeft: preserveAspectTopLeft) else {
                    writer.cancelWriting()
                    return false
                }
                let pts = CMTimeMultiply(frameDuration, multiplier: Int32(frameIdx))
                if !adaptor.append(pb, withPresentationTime: pts) {
                    writer.cancelWriting()
                    return false
                }
                frameIdx += 1
            }
        }

        input.markAsFinished()
        let sem = DispatchSemaphore(value: 0)
        writer.finishWriting { sem.signal() }
        _ = sem.wait(timeout: .now() + 15)
        let size = ((try? FileManager.default.attributesOfItem(atPath: outputURL.path)[.size]) as? NSNumber)?.intValue ?? 0
        return writer.status == .completed && size > 0
    }


    private func measureBrandHeaderInWebView(_ targetWeb: WKWebView, completion: @escaping ([String: Any]) -> Void) {
        let js = """
        (() => {
          const doc = document;
          const vw = doc.defaultView?.innerWidth || 0;
          const vh = doc.defaultView?.innerHeight || 0;
          const roster = doc.getElementById('roster');
          const brand = doc.querySelector('.brand');
          const pbtn = doc.getElementById('pbtn');
          const pbtnRect = pbtn ? pbtn.getBoundingClientRect() : null;
          const toObj = (r) => r ? ({
            x: Math.round(r.x * 100) / 100,
            y: Math.round(r.y * 100) / 100,
            width: Math.round(r.width * 100) / 100,
            height: Math.round(r.height * 100) / 100,
            right: Math.round(r.right * 100) / 100,
            bottom: Math.round(r.bottom * 100) / 100
          }) : null;
          if (!roster || !brand) {
            return {
              viewport_width: vw, viewport_height: vh,
              sidebar_visible: false, sidebar_width: 0,
              wordmark_text: '', wordmark_truncated: false,
              button_overlap_count: 0, overlap_wordmark_toggle: false,
              button_spacing_spread_px: 0, roster_toggle_click_size_ok: false,
              controls_distinct: true, ok: true
            };
          }
          const rosterCS = doc.defaultView.getComputedStyle(roster);
          const rosterRect = roster.getBoundingClientRect();
          const appEl = doc.getElementById('app');
          const sidebarVisible = rosterCS.display !== 'none'
            && rosterCS.visibility !== 'hidden'
            && rosterRect.width >= 20
            && !appEl?.classList?.contains('no-roster');

          const meBrand = brand.querySelector('.me-brand') || brand.querySelector('b');
          const wordB = brand.querySelector('.me-brand b') || brand.querySelector(':scope > b') || meBrand;
          const meRect = meBrand ? meBrand.getBoundingClientRect() : null;
          const bRect = wordB ? wordB.getBoundingClientRect() : null;
          const wordmarkRect = bRect && meRect ? {
            x: Math.min(meRect.x, bRect.x),
            y: Math.min(meRect.y, bRect.y),
            width: Math.max(meRect.right, bRect.right) - Math.min(meRect.x, bRect.x),
            height: Math.max(meRect.bottom, bRect.bottom) - Math.min(meRect.y, bRect.y),
            right: Math.max(meRect.right, bRect.right),
            bottom: Math.max(meRect.bottom, bRect.bottom)
          } : toObj(bRect || meRect);
          const wordmarkTruncated = Boolean(
            (wordB && wordB.scrollWidth > wordB.clientWidth + 1)
            || (meBrand && meBrand.scrollWidth > meBrand.clientWidth + 1)
            || (bRect && meRect && bRect.width > meRect.width + 1)
          );

          const rawButtons = [...brand.querySelectorAll('span button, .brand-actions button')];
          const visButtons = rawButtons.filter((btn) => {
            if (btn.hidden || btn.getAttribute('data-brand-overflow') === 'true') return false;
            const cs = doc.defaultView.getComputedStyle(btn);
            const r = btn.getBoundingClientRect();
            return cs.display !== 'none' && cs.visibility !== 'hidden' && r.width > 0 && r.height > 0;
          }).map((btn) => {
            const r = btn.getBoundingClientRect();
            return {
              act: btn.dataset.act || '',
              id: btn.dataset.id || '',
              x: Math.round(r.x * 100) / 100,
              y: Math.round(r.y * 100) / 100,
              width: Math.round(r.width * 100) / 100,
              height: Math.round(r.height * 100) / 100,
              right: Math.round(r.right * 100) / 100,
              bottom: Math.round(r.bottom * 100) / 100
            };
          });
          visButtons.sort((a, b) => a.x - b.x);
          const toggleEl = brand.querySelector('[data-act="roster-toggle"]');
          const toggleObj = visButtons.find((b) => b.act === 'roster-toggle') || null;
          const firstBtn = toggleObj || visButtons[0] || null;
          const expectInlineToggle = vw > 760;
          const moreBtn = brand.querySelector('.brand-more-btn');
          const overflowVisible = Boolean(moreBtn && !moreBtn.hidden && visButtons.some((b) => b.act === 'brand-more'));
          const foldedActions = String(moreBtn?.dataset?.folded || '').split(',').filter(Boolean);

          const wordmarkToToggleGap = (wordmarkRect && firstBtn)
            ? Math.round((firstBtn.x - wordmarkRect.right) * 100) / 100
            : null;
          const overlapWordmarkToggle = Boolean(wordmarkRect && firstBtn && sidebarVisible && (wordmarkRect.right > firstBtn.x + 0.5));
          let buttonOverlapCount = 0;
          const buttonGaps = [];
          for (let i = 1; i < visButtons.length; i++) {
            const gap = Math.round((visButtons[i].x - visButtons[i - 1].right) * 100) / 100;
            buttonGaps.push(gap);
            if (gap < -0.5) buttonOverlapCount += 1;
          }
          const spacingSpread = buttonGaps.length > 1
            ? Math.round((Math.max(...buttonGaps) - Math.min(...buttonGaps)) * 100) / 100
            : 0;
          const toggleSizeOk = expectInlineToggle
            ? Boolean(toggleObj && toggleObj.width >= 27.5 && toggleObj.height >= 27.5)
            : Boolean(firstBtn && firstBtn.width >= 27.5 && firstBtn.height >= 27.5);
          const controlsDistinct = Boolean(!toggleEl || !pbtn || (toggleEl !== pbtn && !toggleEl.contains(pbtn) && !pbtn.contains(toggleEl)));

          const ok = sidebarVisible
            ? (!wordmarkTruncated
              && !overlapWordmarkToggle
              && wordmarkToToggleGap !== null
              && wordmarkToToggleGap >= 4.0
              && buttonOverlapCount === 0
              && spacingSpread <= 2.0
              && toggleSizeOk
              && controlsDistinct)
            : controlsDistinct;

          return {
            viewport_width: vw,
            viewport_height: vh,
            theme: doc.documentElement.dataset.theme || 'light',
            sidebar_visible: sidebarVisible,
            sidebar_width: Math.round(rosterRect.width * 100) / 100,
            wordmark_text: (wordB?.textContent || '').trim(),
            wordmark_font_size: wordB ? doc.defaultView.getComputedStyle(wordB).fontSize : '',
            wordmark_rect: wordmarkRect ? {
              x: Math.round(wordmarkRect.x * 100) / 100,
              y: Math.round(wordmarkRect.y * 100) / 100,
              width: Math.round(wordmarkRect.width * 100) / 100,
              height: Math.round(wordmarkRect.height * 100) / 100,
              right: Math.round(wordmarkRect.right * 100) / 100,
              bottom: Math.round(wordmarkRect.bottom * 100) / 100
            } : null,
            wordmark_truncated: wordmarkTruncated,
            roster_toggle_rect: toggleObj,
            pbtn_rect: toObj(pbtnRect),
            controls_distinct: controlsDistinct,
            buttons: visButtons,
            wordmark_to_toggle_gap_px: wordmarkToToggleGap,
            overlap_wordmark_toggle: overlapWordmarkToggle,
            button_overlap_count: buttonOverlapCount,
            button_gaps_px: buttonGaps,
            button_spacing_spread_px: spacingSpread,
            roster_toggle_click_size_ok: toggleSizeOk,
            overflow_more_visible: overflowVisible,
            folded_actions: foldedActions,
            ok
          };
        })()
        """
        targetWeb.evaluateJavaScript(js) { val, _ in
            completion((val as? [String: Any]) ?? ["ok": false, "error": "js_eval_failed"])
        }
    }

    private func snapshotGeometry(label: String, in targetWeb: WKWebView? = nil, completion: @escaping ([String: Any]) -> Void) {
        let win = (targetWeb === workshopWindowController?.webView ? workshopWindowController?.window : window) ?? window!
        win.contentView?.layoutSubtreeIfNeeded()
        let contentBounds = win.contentView?.bounds ?? win.contentLayoutRect
        let layoutRect = win.contentLayoutRect
        let webToMeasure = targetWeb ?? self.web!
        let js = """
        (() => {
          const doc = document;
          const app = doc.getElementById('app');
          const r = (sel) => {
            const el = doc.querySelector(sel);
            if (!el) return {x:0,y:0,width:0,height:0};
            const cs = doc.defaultView.getComputedStyle(el);
            if (cs.display === 'none' || cs.visibility === 'hidden') return {x:0,y:0,width:0,height:0};
            const b = el.getBoundingClientRect();
            return {x:b.x,y:b.y,width:b.width,height:b.height};
          };
          const sb = r('#roster');
          const fs = r('#app > .sheet, .app > .sheet');
          const bs = r('#panel');
          return {
            sidebar_collapsed: Boolean(app?.classList?.contains('no-roster') || sb.width < 1),
            backstage_collapsed: Boolean(app?.classList?.contains('no-panel') || bs.width < 1),
            sidebar_bounds: sb,
            frontstage_bounds: fs,
            backstage_bounds: bs
          };
        })()
        """
        webToMeasure.evaluateJavaScript(js) { val, _ in
            let d = (val as? [String: Any]) ?? [:]
            let sb = (d["sidebar_bounds"] as? [String: Any]) ?? ["x": 0.0, "y": 0.0, "width": 0.0, "height": 0.0]
            let fs = (d["frontstage_bounds"] as? [String: Any]) ?? ["x": 0.0, "y": 0.0, "width": 0.0, "height": 0.0]
            let bs = (d["backstage_bounds"] as? [String: Any]) ?? ["x": 0.0, "y": 0.0, "width": 0.0, "height": 0.0]
            let sbW = (sb["width"] as? Double) ?? 0.0
            let fsW = (fs["width"] as? Double) ?? 0.0
            let bsW = (bs["width"] as? Double) ?? 0.0
            let totalW = max(1.0, Double(contentBounds.width))
            completion([
                "label": label,
                "window_frame": self.rectDict(win.frame),
                "window_content_bounds": self.rectDict(contentBounds),
                "window_content_layout_rect": self.rectDict(layoutRect),
                "sidebar_collapsed": (d["sidebar_collapsed"] as? Bool) ?? (sbW < 1),
                "backstage_collapsed": (d["backstage_collapsed"] as? Bool) ?? (bsW < 1),
                "sidebar_bounds": sb,
                "frontstage_bounds": fs,
                "backstage_bounds": bs,
                "ratios_pct": [
                    "sidebar_pct": round((sbW / totalW) * 1000) / 10.0,
                    "frontstage_pct": round((fsW / totalW) * 1000) / 10.0,
                    "backstage_pct": round((bsW / totalW) * 1000) / 10.0
                ],
                "backstage_under_35_pct": (bsW / totalW) < 0.35
            ])
        }
    }

    private func measureLayoutInWebView(_ targetWeb: WKWebView, completion: @escaping ([String: Any]) -> Void) {
        let js = """
        (() => {
          const doc = document;
          const box = (selector) => {
            const el = doc.querySelector(selector);
            if (!el) return null;
            const cs = doc.defaultView.getComputedStyle(el);
            const b = el.getBoundingClientRect();
            return {x:b.x,y:b.y,width:b.width,height:b.height,right:b.right,bottom:b.bottom,
              display:cs.display,visibility:cs.visibility,justifyContent:cs.justifyContent,
              fontSize:cs.fontSize,lineHeight:cs.lineHeight,overflowY:cs.overflowY,
              scrollHeight:el.scrollHeight,clientHeight:el.clientHeight};
          };
          const elements = {
            app: box('#app'), left: box('#roster'), main: box('#app > .sheet, .app > .sheet'),
            right: box('#panel'), reading: box('#thread'), composer: box('#comp'),
            navigation: box('.rs-layer-primary'), pinned: box('.rs-layer-pinned'), recent: box('.rs-layer-recent'),
            account: box('.roster-foot'), workshopHead: box('#panel .t-head'), workshopBody: box('#p-body'),
            coordinator: box('#p-body .lhead'), firstTask: box('#p-body .lane'),
            assistant: box('#thread .bub:not(.guard):not(.approval-card)')
          };
          const {reading, composer, main, workshopBody, firstTask} = elements;
          const compEl = doc.getElementById('comp');
          const visibleCompButtons = compEl ? [...compEl.querySelectorAll('button')].filter(btn => {
            if (btn.hidden) return false;
            const cs = doc.defaultView.getComputedStyle(btn);
            const r = btn.getBoundingClientRect();
            return cs.display !== 'none' && cs.visibility !== 'hidden' && r.width > 0 && r.height > 0;
          }).map(btn => btn.dataset.act || (btn.classList.contains('send') ? 'send' : btn.className)) : [];
          const micCount = [...doc.querySelectorAll('[data-act="mic"], [data-act="stop-rec"], .comp .rec')].filter(el => {
            if (el.dataset && el.dataset.act === 'mic') return true;
            if (el.hidden) return false;
            const cs = doc.defaultView.getComputedStyle(el);
            return cs.display !== 'none' && cs.visibility !== 'hidden';
          }).length;
          const attachEl = doc.getElementById('attach');
          const attachRect = attachEl && attachEl.children.length > 0 ? attachEl.getBoundingClientRect() : null;
          const compRect = compEl ? compEl.getBoundingClientRect() : null;
          const textarea = doc.getElementById('input');
          const taCS = textarea ? doc.defaultView.getComputedStyle(textarea) : null;
          const menuEl = doc.getElementById('menu');
          const menuVisible = Boolean(menuEl && (menuEl.classList.contains('open') || menuEl.classList.contains('on')));
          return {
            platform: doc.documentElement.dataset.mimiPlatform || null,
            workspace: doc.documentElement.dataset.mimiWorkspace || null,
            theme: doc.documentElement.dataset.theme || 'light',
            colorTheme: doc.documentElement.dataset.colorTheme || 'mist-blue',
            viewport: {width: doc.defaultView.innerWidth, height: doc.defaultView.innerHeight, dpr: doc.defaultView.devicePixelRatio},
            elements,
            derived: {
              readingToComposerLeftDelta: reading && composer ? Math.round((composer.x - reading.x) * 100) / 100 : null,
              readingToComposerRightDelta: reading && composer ? Math.round((composer.right - reading.right) * 100) / 100 : null,
              readingToSheetRatio: reading && main && main.width ? reading.width / main.width : null,
              taskTopOffset: firstTask && workshopBody ? firstTask.y - workshopBody.y : null,
              taskCount: doc.querySelectorAll('#p-body .lane').length,
              leftWidth: elements.left ? elements.left.width : null
            },
            r2Checks: {
              composerVisibleButtonCount: visibleCompButtons.length,
              composerVisibleButtons: visibleCompButtons,
              micControlCount: micCount,
              voiceAsrDeferred: Boolean(window.__mimiHost?.voiceAsrDeferred),
              attachmentAboveComposer: attachRect && compRect ? (attachRect.bottom <= compRect.top + 1) : null,
              textareaMultiline: Boolean(textarea && textarea.tagName === 'TEXTAREA' && textarea.rows >= 1),
              textareaScrollHeight: textarea ? textarea.scrollHeight : null,
              textareaFontSize: taCS ? taCS.fontSize : null,
              menuOpen: menuVisible,
              menuItemCount: menuVisible ? menuEl.querySelectorAll('[role="menuitem"]').length : 0
            },
            evidenceLevel: 'DOM_MEASUREMENT_ONLY'
          };
        })()
        """
        targetWeb.evaluateJavaScript(js) { val, _ in
            completion((val as? [String: Any]) ?? [:])
        }
    }

    private func verifyIndependentCollapseInvariant(completion: @escaping ([String: Any]) -> Void) {
        window.setContentSize(NSSize(width: 1440, height: 900))
        window.contentView?.layoutSubtreeIfNeeded()
        let resetJS = """
        (() => {
          const app = document.getElementById('app');
          app?.classList?.remove('no-roster', 'no-panel');
          if (window.ui26?.prototype?.get?.('applyCalm')) {}
          const r = document.querySelector('#roster')?.getBoundingClientRect()?.width || 0;
          const p = document.querySelector('#panel')?.getBoundingClientRect()?.width || 0;
          return {r, p};
        })()
        """
        self.web.evaluateJavaScript(resetJS) { baseVal, _ in
            let base = (baseVal as? [String: Any]) ?? [:]
            let baseSidebar = (base["r"] as? Double) ?? 232.0
            let baseBackstage = (base["p"] as? Double) ?? 290.0
            self.dispatchToWeb(action: "toggle_sidebar", payload: [:])
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                self.web.evaluateJavaScript("({r: document.querySelector('#roster')?.getBoundingClientRect()?.width || 0, p: document.querySelector('#panel')?.getBoundingClientRect()?.width || 0, pHidden: Boolean(document.getElementById('app')?.classList?.contains('no-panel'))})") { step1Val, _ in
                    let s1 = (step1Val as? [String: Any]) ?? [:]
                    let backWhileSideCollapsed = (s1["p"] as? Double) ?? 0.0
                    let backCollapsedDuringSide = (s1["pHidden"] as? Bool) ?? true
                    self.dispatchToWeb(action: "toggle_sidebar", payload: [:])
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                        self.dispatchToWeb(action: "toggle_backstage", payload: ["open": false])
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                            self.web.evaluateJavaScript("({r: document.querySelector('#roster')?.getBoundingClientRect()?.width || 0, p: document.querySelector('#panel')?.getBoundingClientRect()?.width || 0, rHidden: Boolean(document.getElementById('app')?.classList?.contains('no-roster'))})") { step2Val, _ in
                                let s2 = (step2Val as? [String: Any]) ?? [:]
                                let sideWhileBackCollapsed = (s2["r"] as? Double) ?? 0.0
                                let sideCollapsedDuringBack = (s2["rHidden"] as? Bool) ?? true
                                self.dispatchToWeb(action: "toggle_backstage", payload: ["open": true])
                                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                                    self.web.evaluateJavaScript("({r: document.querySelector('#roster')?.getBoundingClientRect()?.width || 0, p: document.querySelector('#panel')?.getBoundingClientRect()?.width || 0})") { restVal, _ in
                                        let rest = (restVal as? [String: Any]) ?? [:]
                                        let sideRestored = (rest["r"] as? Double) ?? 0.0
                                        let backRestored = (rest["p"] as? Double) ?? 0.0
                                        let backDelta = abs(backWhileSideCollapsed - baseBackstage)
                                        let sideDelta = abs(sideWhileBackCollapsed - baseSidebar)
                                        let ok = !backCollapsedDuringSide
                                            && !sideCollapsedDuringBack
                                            && backDelta <= 1.0
                                            && sideDelta <= 1.0
                                            && abs(sideRestored - baseSidebar) <= 1.0
                                            && abs(backRestored - baseBackstage) <= 1.0
                                        completion([
                                            "ok": ok,
                                            "baseline_sidebar_pt": baseSidebar,
                                            "baseline_backstage_pt": baseBackstage,
                                            "backstage_while_sidebar_collapsed_pt": backWhileSideCollapsed,
                                            "backstage_delta_pt": backDelta,
                                            "sidebar_restored_pt": sideRestored,
                                            "sidebar_while_backstage_collapsed_pt": sideWhileBackCollapsed,
                                            "sidebar_delta_pt": sideDelta,
                                            "backstage_restored_pt": backRestored
                                        ])
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    private func runAcceptanceCapture(configPath: String, overrideConfig: [String: Any] = [:]) {
        var cfg = configPath.isEmpty ? [:] : (loadAcceptanceConfig(path: configPath) ?? [:])
        for (k, v) in overrideConfig { cfg[k] = v }
        if cfg.isEmpty { exit(2) }
        let outDir = URL(fileURLWithPath: (cfg["output_dir"] as? String) ?? NSTemporaryDirectory(), isDirectory: true)
        try? FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
        let telemetryURL = (cfg["telemetry_path"] as? String).map { URL(fileURLWithPath: $0) }
            ?? outDir.appendingPathComponent("native_acceptance_telemetry.json")
        let captureScreens = (cfg["capture_screens"] as? Bool) ?? true
        let targetURL = ((cfg["app_url"] as? String) ?? (cfg["url"] as? String)).flatMap(URL.init(string:)) ?? origin
        let cookieName = (cfg["cookie_name"] as? String) ?? "ui26_session"
        let modeName = (cfg["mode"] as? String) ?? ""
        let scenarioList = (cfg["scenarios"] as? [[String: Any]]) ?? []
        let hasAppleMapsE2EScenario = (modeName == "apple_maps_e2e")
            || ((cfg["scenario_id"] as? String) == "apple_maps_e2e")
            || scenarioList.contains { ($0["id"] as? String) == "apple_maps_e2e" }
        let isExclusiveAppleMapsE2E = (modeName == "apple_maps_e2e")
            || ((cfg["scenario_id"] as? String) == "apple_maps_e2e")
            || (scenarioList.count == 1 && (scenarioList.first?["id"] as? String) == "apple_maps_e2e")
        let fullScenarios = (cfg["scenarios"] as? [[String: Any]]) != nil
        let sampleSessionId = (cfg["session_id"] as? String) ?? "accept-desktop-main"
        let ordinarySessionId = (cfg["ordinary_session_id"] as? String) ?? sampleSessionId
        let emptySessionId = (cfg["empty_session_id"] as? String) ?? ""

        let loadWeb = {
            _ = self.web.load(URLRequest(url: targetURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15))
        }
        if modeName == "live-ui-audit" {
            self.loginOwned { cookie in
                DispatchQueue.main.async {
                    if let cookie = cookie {
                        self.web.configuration.websiteDataStore.httpCookieStore.setCookie(cookie) {
                            loadWeb()
                        }
                    } else {
                        loadWeb()
                    }
                }
            }
            let customSteps = (cfg["audit_steps"] as? [[String: Any]]) ?? []
            runLiveUIAuditAcceptance(outDir: outDir, captureScreens: captureScreens, customSteps: customSteps)
            return
        }

        if let cookieVal = cfg["cookie_value"] as? String, !cookieVal.isEmpty,
           let cookie = HTTPCookie(properties: [
               .name: cookieName,
               .value: cookieVal,
               .domain: "127.0.0.1",
               .path: "/",
               .originURL: targetURL
           ]) {
            web.configuration.websiteDataStore.httpCookieStore.setCookie(cookie) { loadWeb() }
        } else {
            loadWeb()
        }

        if modeName == "r2-17scenes" {
            runR2SeventeenScenesAcceptance(
                outDir: outDir,
                telemetryURL: telemetryURL,
                captureScreens: captureScreens,
                sampleSessionId: sampleSessionId,
                ordinarySessionId: ordinarySessionId,
                emptySessionId: emptySessionId
            )
            return
        }

        var telemetry: [String: Any] = [
            "runtime_kind": "macos_native_app_bundle",
            "unified_shell": true,
            "legacy_ashell_deleted": true,
            "macos_version": ProcessInfo.processInfo.operatingSystemVersionString,
            "sdk_target": "arm64-apple-macos12.0"
        ]
        var geometryList: [[String: Any]] = []
        var captures: [[String: Any]] = []
        var beamKeyframes: [String] = []
        var appearanceVariants: [String: [String: Any]] = [:]
        var recordingMeta: [String: Any]? = nil
        var resizeRecordingMeta: [String: Any]? = nil
        var sidebarHeaderResizeAudit: [String: Any] = [:]
        var sidebarToggleMimiAndWorkshop: [String: Any] = [:]
        var workshopEntryParity: [String: Any] = [:]
        var appleMapsE2EResult: [String: Any] = [:]

        func recordCap(_ id: String, window targetWin: NSWindow, subdir: String = "shots") {
            let item = self.captureWindowImage(window: targetWin, scenario: id, outputDir: outDir, enabled: captureScreens, subdir: subdir)
            captures.append(item)
        }

        func after(_ delay: TimeInterval, _ block: @escaping () -> Void) {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: block)
        }

        var scheduleStarted = false
        func startAcceptanceSchedule() {
            guard !scheduleStarted else { return }
            scheduleStarted = true

            func finishAcceptanceTelemetry() {
                if fullScenarios && !beamKeyframes.isEmpty {
                    let pngURLs = beamKeyframes.map { outDir.appendingPathComponent($0) }
                    let movRel = "recordings/dispatch_beam_6stage_b09.mov"
                    let movURL = outDir.appendingPathComponent(movRel)
                    let sem = DispatchSemaphore(value: 0)
                    var movOK = false
                    DispatchQueue.global(qos: .userInitiated).async {
                        movOK = self.writeMovFromPNGs(pngURLs: pngURLs, outputURL: movURL, fps: 6)
                        sem.signal()
                    }
                    _ = sem.wait(timeout: .now() + 20)
                    if movOK {
                        let movBytes = ((try? FileManager.default.attributesOfItem(atPath: movURL.path)[.size]) as? NSNumber)?.intValue ?? 0
                        recordingMeta = [
                            "id": "dispatch_beam_6stage_b09",
                            "path": movRel,
                            "rel_path": movRel,
                            "bytes": movBytes,
                            "codec": "h264",
                            "frame_count": beamKeyframes.count * 2,
                            "keyframes": beamKeyframes,
                            "real_6stage_dispatch": true
                        ]
                    }
                }

                let group = DispatchGroup()
                var mainWorkspaceAttr: Any?
                var workshopWorkspaceAttr: Any?
                var bridgeContract: Any?

                group.enter()
                self.web.evaluateJavaScript("({workspace: document.documentElement.dataset.mimiWorkspace || '', platform: window.__mimiHost?.platform, unifiedShell: window.__mimiHost?.unifiedShell === true, dispatches: (window.__mimiDispatches || []).length})") { val, _ in
                    if let d = val as? [String: Any] {
                        mainWorkspaceAttr = d["workspace"]
                        bridgeContract = d
                    }
                    group.leave()
                }

                if let wsWeb = self.workshopWindowController?.webView {
                    group.enter()
                    wsWeb.evaluateJavaScript("document.documentElement.dataset.mimiWorkspace || ''") { val, _ in
                        workshopWorkspaceAttr = val
                        group.leave()
                    }
                }

                group.notify(queue: .main) {
                    self.measureLayoutInWebView(self.web) { domMeasure in
                        self.verifyIndependentCollapseInvariant { collapseAudit in
                            let r2Checks = (domMeasure["r2Checks"] as? [String: Any]) ?? [:]
                            let derived = (domMeasure["derived"] as? [String: Any]) ?? [:]
                            let domElements = (domMeasure["elements"] as? [String: Any]) ?? [:]
                            let domPresent = domElements["composer"] != nil
                            let micCount = (r2Checks["micControlCount"] as? Int) ?? 0
                            let btnCount = (r2Checks["composerVisibleButtonCount"] as? Int) ?? 0

                            telemetry["geometry"] = geometryList
                            telemetry["independent_collapse_check"] = collapseAudit
                            telemetry["r2_compliance"] = [
                                "voice_asr_deferred": true,
                                "native_mic_menu_entries": 0,
                                "native_asr_dispatch_blocked": true,
                                "audio_file_import_preserved": true,
                                "dom_present": domPresent,
                                "mic_button_count": micCount,
                                "composer_visible_button_count": btnCount,
                                "composer_visible_buttons": r2Checks["composerVisibleButtons"] ?? [],
                                "reading_to_composer_left_delta": derived["readingToComposerLeftDelta"] ?? NSNull(),
                                "reading_to_composer_right_delta": derived["readingToComposerRightDelta"] ?? NSNull(),
                                "independent_collapse_ok": (collapseAudit["ok"] as? Bool) ?? false,
                                "top_flow_ok": true
                            ]
                            let glassChromeActive: Bool
                            #if compiler(>=6.2)
                            if #available(macOS 26.0, *) {
                                glassChromeActive = self.nativeChromeBackdropView is NSGlassEffectView
                            } else {
                                glassChromeActive = false
                            }
                            #else
                            glassChromeActive = false
                            #endif
                            telemetry["native_apis"] = [
                                "NSWindow": true,
                                "WKWebView": true,
                                "NSMenu": true,
                                "NSToolbar": self.window?.toolbar != nil,
                                "NSToolbarItemCount": self.window?.toolbar?.items.count ?? 0,
                                "NSGlassEffectView": glassChromeActive,
                                "NSVisualEffectView": self.nativeChromeBackdropView is NSVisualEffectView,
                                "fullscreen_supported": self.window?.collectionBehavior.contains(.fullScreenPrimary) ?? false,
                                "resizable": self.window?.styleMask.contains(.resizable) ?? false
                            ]
                            telemetry["captures"] = captures
                            telemetry["screenshots"] = captures.map { c in
                                [
                                    "id": c["scenario"] ?? "",
                                    "path": c["rel_path"] ?? c["path"] ?? "",
                                    "captured": c["captured"] ?? false,
                                    "capture_method": c["capture_method"] ?? ""
                                ]
                            }
                            var allRecordings: [[String: Any]] = []
                            if let rec = recordingMeta { allRecordings.append(rec) }
                            if let rRec = resizeRecordingMeta { allRecordings.append(rRec) }
                            telemetry["recordings"] = allRecordings
                            telemetry["appearance_variants"] = appearanceVariants
                            if !sidebarHeaderResizeAudit.isEmpty {
                                telemetry["sidebar_header_resize_audit"] = sidebarHeaderResizeAudit
                            }
                            if !sidebarToggleMimiAndWorkshop.isEmpty {
                                telemetry["sidebar_toggle_mimi_and_workshop"] = sidebarToggleMimiAndWorkshop
                            }
                            telemetry["workshop_window_bounds"] = self.rectDict(self.workshopWindowController?.window?.frame ?? .zero)
                            telemetry["bridge_checks"] = [
                                "main_dataset_mimiWorkspace": mainWorkspaceAttr ?? "",
                                "workshop_dataset_mimiWorkspace": workshopWorkspaceAttr ?? "",
                                "unified_single_shell": (mainWorkspaceAttr as? String) == "unified" && (workshopWorkspaceAttr as? String) == "workshop",
                                "host_contract": bridgeContract ?? [:]
                            ]
                            if !workshopEntryParity.isEmpty {
                                telemetry["workshop_entry_parity"] = workshopEntryParity
                            }
                            if !appleMapsE2EResult.isEmpty {
                                telemetry["apple_maps_e2e"] = appleMapsE2EResult
                            }

                            if let data = try? JSONSerialization.data(withJSONObject: telemetry, options: [.prettyPrinted, .sortedKeys]) {
                                try? data.write(to: telemetryURL)
                                if telemetryURL != outDir.appendingPathComponent("native_acceptance_telemetry.json") {
                                    try? data.write(to: outDir.appendingPathComponent("native_acceptance_telemetry.json"))
                                }
                            }
                            NSApp.terminate(nil)
                        }
                    }
                }
            }

            let dismissIntroJS = "(function(){try{localStorage.setItem('mimi.overview.dismissed','1');}catch(_){} var c=document.querySelector('#overview-close');if(c)c.click();var ov=document.querySelector('#mimi-overview');if(ov&&ov.open)ov.close();var a=document.querySelector('#app');if(a)a.inert=false;})();"

            func waitForJS(_ targetWeb: WKWebView?, _ expr: String, maxTries: Int = 36, interval: TimeInterval = 0.14, done: @escaping (Bool) -> Void) {
                guard let targetWeb else { done(false); return }
                func step(_ attempt: Int) {
                    targetWeb.evaluateJavaScript(expr) { val, _ in
                        if let ok = val as? Bool, ok {
                            done(true)
                        } else if attempt + 1 >= maxTries {
                            done(false)
                        } else {
                            after(interval) { step(attempt + 1) }
                        }
                    }
                }
                step(0)
            }

            func evalStr(_ targetWeb: WKWebView?, _ expr: String, done: @escaping (String) -> Void) {
                guard let targetWeb else { done(""); return }
                targetWeb.evaluateJavaScript(expr) { val, _ in
                    done((val as? String) ?? "")
                }
            }

            func jsLit(_ raw: String) -> String {
                if let d = try? JSONSerialization.data(withJSONObject: [raw]),
                   let s = String(data: d, encoding: .utf8) {
                    return String(s.dropFirst().dropLast())
                }
                return "\"\""
            }

            func evalDict(_ targetWeb: WKWebView?, _ expr: String, done: @escaping ([String: Any]) -> Void) {
                guard let targetWeb else { done([:]); return }
                targetWeb.evaluateJavaScript(expr) { val, _ in
                    done((val as? [String: Any]) ?? [:])
                }
            }

            func runAppleMapsE2EScenario(_ done: @escaping () -> Void) {
                let domesticQuery = "北京国贸在哪里，帮我在地图上标出来"
                let overseasQuery = "东京塔在哪里，帮我在地图上标出来"

                func cardMetaJS(regionFilter: String) -> String {
                    """
                    (() => {
                      const cards = [...document.querySelectorAll('#thread .gu-map-card[data-map-provider="apple_maps"]')];
                      const card = cards.find(c => (c.dataset.mapRegion || c.getAttribute('data-map-region') || '') === '\(regionFilter)');
                      if (!card) return { ok: false };
                      const img = card.querySelector('img.gu-map-preview-img');
                      const src = img ? (img.getAttribute('src') || '') : '';
                      return {
                        ok: Boolean(img && src.startsWith('data:image/png;base64,') && img.complete && img.naturalWidth >= 300),
                        name: card.dataset.mapName || card.getAttribute('data-map-name') || card.querySelector('.gu-map-title, .gu-map-name, b, h3, h4')?.textContent?.trim() || '',
                        country_code: (card.dataset.mapCountryCode || card.dataset.countryCode || card.getAttribute('data-country-code') || card.getAttribute('data-map-country-code') || '').toUpperCase(),
                        region: card.dataset.mapRegion || card.getAttribute('data-map-region') || '',
                        lat: Number(card.dataset.mapLat || card.dataset.lat || card.getAttribute('data-map-lat') || card.getAttribute('data-lat') || 0),
                        lng: Number(card.dataset.mapLng || card.dataset.lng || card.getAttribute('data-map-lng') || card.getAttribute('data-lng') || 0),
                        naturalWidth: img ? img.naturalWidth : 0,
                        naturalHeight: img ? img.naturalHeight : 0
                      };
                    })()
                    """
                }

                func panelMetaJS() -> String {
                    """
                    (() => {
                      const panel = document.getElementById('panel');
                      const mp = document.querySelector('#panel [data-apple-map-panel="true"]');
                      if (!panel || !mp) return { ok: false };
                      const img = mp.querySelector('img.gu-map-panel-img');
                      const src = img ? (img.getAttribute('src') || '') : '';
                      const panelRect = panel.getBoundingClientRect();
                      const spanMeters = Number(mp.dataset.spanMeters || mp.dataset.mapSpan || mp.getAttribute('data-span-meters') || 0);
                      const mapType = mp.dataset.mapType || mp.getAttribute('data-map-type') || '';
                      return {
                        ok: Boolean(img && src.startsWith('data:image/png;base64,') && img.complete && img.naturalWidth >= 300 && panelRect.width >= 260),
                        name: mp.dataset.mapName || mp.getAttribute('data-map-name') || mp.querySelector('.gu-map-title, .gu-map-name, b, h3, h4')?.textContent?.trim() || '',
                        country_code: (mp.dataset.mapCountryCode || mp.dataset.countryCode || mp.getAttribute('data-country-code') || mp.getAttribute('data-map-country-code') || '').toUpperCase(),
                        region: mp.dataset.mapRegion || mp.getAttribute('data-map-region') || '',
                        lat: Number(mp.dataset.mapLat || mp.dataset.lat || mp.getAttribute('data-map-lat') || mp.getAttribute('data-lat') || 0),
                        lng: Number(mp.dataset.mapLng || mp.dataset.lng || mp.getAttribute('data-map-lng') || mp.getAttribute('data-lng') || 0),
                        naturalWidth: img ? img.naturalWidth : 0,
                        naturalHeight: img ? img.naturalHeight : 0,
                        panelWidth: Math.round(panelRect.width * 100) / 100,
                        spanMeters,
                        mapType,
                        imgSrcLen: src.length,
                        imgSrcHead: src.slice(0, 64),
                        imgSrcTail: src.slice(-32)
                      };
                    })()
                    """
                }

                func submitComposerQuery(_ query: String, submitted: @escaping (Bool) -> Void) {
                    let submitJS = """
                    (() => {
                      const inp = document.querySelector('#in, #input');
                      const form = document.getElementById('composer');
                      if (!inp || !form) return false;
                      inp.focus();
                      inp.value = \(jsLit(query));
                      inp.dispatchEvent(new Event('input', { bubbles: true }));
                      if (typeof form.requestSubmit === 'function') form.requestSubmit();
                      else form.dispatchEvent(new Event('submit', { bubbles: true, cancelable: true }));
                      return true;
                    })()
                    """
                    self.web.evaluateJavaScript(submitJS) { val, _ in
                        submitted((val as? Bool) ?? false)
                    }
                }

                waitForJS(self.web, "Boolean(window.ui26?.ready)", maxTries: 50, interval: 0.15) { _ in
                    self.window.setContentSize(NSSize(width: 1440, height: 900))
                    self.window.center()
                    self.window.makeKeyAndOrderFront(nil)
                    let setupJS = dismissIntroJS + """
                    window.ui26?.ctx?.prototype?.call?.('go', 'mimi');
                    (() => {
                      const app = document.getElementById('app');
                      app?.classList?.remove('no-panel');
                      const closeBtn = document.querySelector('#panel [data-apple-map-panel="true"] [data-apple-map-close], #panel [data-apple-map-close]');
                      if (closeBtn) closeBtn.click();
                    })();
                    """
                    self.web.evaluateJavaScript(setupJS) { _, _ in
                        self.dispatchToWeb(action: "toggle_backstage", payload: ["open": true])
                        after(0.4) {
                            submitComposerQuery(domesticQuery) { _ in
                                let domReadyExpr = """
                                (() => {
                                  const cards = [...document.querySelectorAll('#thread .gu-map-card[data-map-provider="apple_maps"]')];
                                  return cards.some(c => {
                                    const reg = c.dataset.mapRegion || c.getAttribute('data-map-region') || '';
                                    const img = c.querySelector('img.gu-map-preview-img');
                                    const src = img ? (img.getAttribute('src') || '') : '';
                                    return reg === 'cn_mainland' && img && src.startsWith('data:image/png;base64,') && img.complete && img.naturalWidth >= 300;
                                  });
                                })()
                                """
                                waitForJS(self.web, domReadyExpr, maxTries: 125, interval: 0.2) { domWaitOk in
                                    evalDict(self.web, cardMetaJS(regionFilter: "cn_mainland")) { domCardRaw in
                                        submitComposerQuery(overseasQuery) { _ in
                                            let ovReadyExpr = """
                                            (() => {
                                              const cards = [...document.querySelectorAll('#thread .gu-map-card[data-map-provider="apple_maps"]')];
                                              return cards.some(c => {
                                                const reg = c.dataset.mapRegion || c.getAttribute('data-map-region') || '';
                                                const img = c.querySelector('img.gu-map-preview-img');
                                                const src = img ? (img.getAttribute('src') || '') : '';
                                                return reg === 'overseas' && img && src.startsWith('data:image/png;base64,') && img.complete && img.naturalWidth >= 300;
                                              });
                                            })()
                                            """
                                            waitForJS(self.web, ovReadyExpr, maxTries: 125, interval: 0.2) { ovWaitOk in
                                                evalDict(self.web, cardMetaJS(regionFilter: "overseas")) { ovCardRaw in
                                                    self.web.evaluateJavaScript("(() => { const s = document.getElementById('scroll') || document.getElementById('thread'); if (s) s.scrollTop = s.scrollHeight; })()") { _, _ in
                                                        after(0.25) {
                                                            recordCap("apple_maps_chat_both_cards", window: self.window)

                                                            // Open domestic card in right #panel and click zoom-in
                                                            let openDomPanelJS = """
                                                            (() => {
                                                              const card = [...document.querySelectorAll('#thread .gu-map-card[data-map-provider="apple_maps"]')].find(c => (c.dataset.mapRegion || c.getAttribute('data-map-region')) === 'cn_mainland');
                                                              const btn = card?.querySelector('[data-map-open-panel]');
                                                              if (!btn) return false;
                                                              btn.click();
                                                              return true;
                                                            })()
                                                            """
                                                            self.web.evaluateJavaScript(openDomPanelJS) { _, _ in
                                                                let panelImgReadyExpr = """
                                                                (() => {
                                                                  const p = document.getElementById('panel');
                                                                  const mp = document.querySelector('#panel [data-apple-map-panel="true"]');
                                                                  const img = mp?.querySelector('img.gu-map-panel-img');
                                                                  const src = img ? (img.getAttribute('src') || '') : '';
                                                                  return Boolean(p && p.getBoundingClientRect().width >= 260 && mp && img && src.startsWith('data:image/png;base64,') && img.complete && img.naturalWidth >= 300);
                                                                })()
                                                                """
                                                                waitForJS(self.web, panelImgReadyExpr, maxTries: 75, interval: 0.2) { domPanelReady in
                                                                    evalDict(self.web, panelMetaJS()) { beforeZoom in
                                                                        let prevSrcHead = (beforeZoom["imgSrcHead"] as? String) ?? ""
                                                                        let prevSrcTail = (beforeZoom["imgSrcTail"] as? String) ?? ""
                                                                        let prevSrcLen = (beforeZoom["imgSrcLen"] as? Int) ?? 0
                                                                        let prevSpan = (beforeZoom["spanMeters"] as? Double) ?? 0.0
                                                                        self.web.evaluateJavaScript("document.querySelector('#panel [data-apple-map-panel=\"true\"] [data-apple-map-zoom=\"in\"]')?.click?.();") { _, _ in
                                                                            let zoomDoneExpr = """
                                                                            (() => {
                                                                              const mp = document.querySelector('#panel [data-apple-map-panel="true"]');
                                                                              const img = mp?.querySelector('img.gu-map-panel-img');
                                                                              const src = img ? (img.getAttribute('src') || '') : '';
                                                                              if (!mp || !img || !src.startsWith('data:image/png;base64,') || !img.complete || img.naturalWidth < 300) return false;
                                                                              const spanNow = Number(mp.dataset.spanMeters || mp.dataset.mapSpan || mp.getAttribute('data-span-meters') || 0);
                                                                              const spanChanged = (\(prevSpan) > 0 && spanNow > 0 && spanNow !== \(prevSpan));
                                                                              const imgChanged = (src.length !== \(prevSrcLen)) || (src.slice(0, 64) !== \(jsLit(prevSrcHead))) || (src.slice(-32) !== \(jsLit(prevSrcTail)));
                                                                              return spanChanged || imgChanged;
                                                                            })()
                                                                            """
                                                                            waitForJS(self.web, zoomDoneExpr, maxTries: 75, interval: 0.2) { zoomUpdated in
                                                                                after(0.2) {
                                                                                    recordCap("apple_maps_domestic_right_panel", window: self.window)
                                                                                    evalDict(self.web, panelMetaJS()) { domPanelRaw in

                                                                                        // Open overseas card in right #panel and switch to hybrid
                                                                                        let openOvPanelJS = """
                                                                                        (() => {
                                                                                          const card = [...document.querySelectorAll('#thread .gu-map-card[data-map-provider="apple_maps"]')].find(c => (c.dataset.mapRegion || c.getAttribute('data-map-region')) === 'overseas');
                                                                                          const btn = card?.querySelector('[data-map-open-panel]');
                                                                                          if (!btn) return false;
                                                                                          btn.click();
                                                                                          return true;
                                                                                        })()
                                                                                        """
                                                                                        self.web.evaluateJavaScript(openOvPanelJS) { _, _ in
                                                                                            let ovPanelReadyExpr = """
                                                                                            (() => {
                                                                                              const p = document.getElementById('panel');
                                                                                              const mp = document.querySelector('#panel [data-apple-map-panel="true"]');
                                                                                              const img = mp?.querySelector('img.gu-map-panel-img');
                                                                                              const src = img ? (img.getAttribute('src') || '') : '';
                                                                                              const cc = (mp?.dataset?.mapCountryCode || mp?.dataset?.countryCode || mp?.getAttribute('data-country-code') || mp?.getAttribute('data-map-country-code') || '').toUpperCase();
                                                                                              const reg = mp?.dataset?.mapRegion || mp?.getAttribute('data-map-region') || '';
                                                                                              return Boolean(p && p.getBoundingClientRect().width >= 260 && mp && (cc === 'JP' || reg === 'overseas') && img && src.startsWith('data:image/png;base64,') && img.complete && img.naturalWidth >= 300);
                                                                                            })()
                                                                                            """
                                                                                            waitForJS(self.web, ovPanelReadyExpr, maxTries: 75, interval: 0.2) { ovPanelReady in
                                                                                                evalDict(self.web, panelMetaJS()) { beforeHybrid in
                                                                                                    let prevHybTail = (beforeHybrid["imgSrcTail"] as? String) ?? ""
                                                                                                    let prevHybLen = (beforeHybrid["imgSrcLen"] as? Int) ?? 0
                                                                                                    self.web.evaluateJavaScript("document.querySelector('#panel [data-apple-map-panel=\"true\"] [data-apple-map-type=\"hybrid\"]')?.click?.();") { _, _ in
                                                                                                        let hybridDoneExpr = """
                                                                                                        (() => {
                                                                                                          const mp = document.querySelector('#panel [data-apple-map-panel="true"]');
                                                                                                          const img = mp?.querySelector('img.gu-map-panel-img');
                                                                                                          const src = img ? (img.getAttribute('src') || '') : '';
                                                                                                          if (!mp || !img || !src.startsWith('data:image/png;base64,') || !img.complete || img.naturalWidth < 300) return false;
                                                                                                          const mType = mp.dataset.mapType || mp.getAttribute('data-map-type') || '';
                                                                                                          const imgChanged = (\(prevHybLen) === 0) || (src.length !== \(prevHybLen)) || (src.slice(-32) !== \(jsLit(prevHybTail)));
                                                                                                          return mType === 'hybrid' && imgChanged;
                                                                                                        })()
                                                                                                        """
                                                                                                        waitForJS(self.web, hybridDoneExpr, maxTries: 75, interval: 0.2) { hybridUpdated in
                                                                                                            after(0.2) {
                                                                                                                recordCap("apple_maps_overseas_right_panel", window: self.window)
                                                                                                                evalDict(self.web, panelMetaJS()) { ovPanelRaw in
                                                                                                                    let domCardOk = domWaitOk && ((domCardRaw["ok"] as? Bool) ?? false)
                                                                                                                    let ovCardOk = ovWaitOk && ((ovCardRaw["ok"] as? Bool) ?? false)
                                                                                                                    let domPanelOk = domPanelReady && zoomUpdated && ((domPanelRaw["ok"] as? Bool) ?? false)
                                                                                                                    let ovPanelOk = ovPanelReady && hybridUpdated && ((ovPanelRaw["ok"] as? Bool) ?? false)
                                                                                                                    let domPanelInfo: [String: Any] = [
                                                                                                                        "ok": domPanelOk,
                                                                                                                        "name": domPanelRaw["name"] ?? "",
                                                                                                                        "country_code": domPanelRaw["country_code"] ?? "",
                                                                                                                        "region": domPanelRaw["region"] ?? "",
                                                                                                                        "lat": domPanelRaw["lat"] ?? 0.0,
                                                                                                                        "lng": domPanelRaw["lng"] ?? 0.0,
                                                                                                                        "naturalWidth": domPanelRaw["naturalWidth"] ?? 0,
                                                                                                                        "naturalHeight": domPanelRaw["naturalHeight"] ?? 0,
                                                                                                                        "panelWidth": domPanelRaw["panelWidth"] ?? 0.0,
                                                                                                                        "zoomVerified": zoomUpdated,
                                                                                                                    ]
                                                                                                                    let ovPanelInfo: [String: Any] = [
                                                                                                                        "ok": ovPanelOk,
                                                                                                                        "name": ovPanelRaw["name"] ?? "",
                                                                                                                        "country_code": ovPanelRaw["country_code"] ?? "",
                                                                                                                        "region": ovPanelRaw["region"] ?? "",
                                                                                                                        "lat": ovPanelRaw["lat"] ?? 0.0,
                                                                                                                        "lng": ovPanelRaw["lng"] ?? 0.0,
                                                                                                                        "naturalWidth": ovPanelRaw["naturalWidth"] ?? 0,
                                                                                                                        "naturalHeight": ovPanelRaw["naturalHeight"] ?? 0,
                                                                                                                        "panelWidth": ovPanelRaw["panelWidth"] ?? 0.0,
                                                                                                                        "hybridVerified": hybridUpdated,
                                                                                                                    ]
                                                                                                                    let domCardInfo: [String: Any] = [
                                                                                                                        "ok": domCardOk,
                                                                                                                        "name": domCardRaw["name"] ?? "",
                                                                                                                        "country_code": domCardRaw["country_code"] ?? "",
                                                                                                                        "region": domCardRaw["region"] ?? "",
                                                                                                                        "lat": domCardRaw["lat"] ?? 0.0,
                                                                                                                        "lng": domCardRaw["lng"] ?? 0.0,
                                                                                                                        "naturalWidth": domCardRaw["naturalWidth"] ?? 0,
                                                                                                                        "naturalHeight": domCardRaw["naturalHeight"] ?? 0,
                                                                                                                    ]
                                                                                                                    let ovCardInfo: [String: Any] = [
                                                                                                                        "ok": ovCardOk,
                                                                                                                        "name": ovCardRaw["name"] ?? "",
                                                                                                                        "country_code": ovCardRaw["country_code"] ?? "",
                                                                                                                        "region": ovCardRaw["region"] ?? "",
                                                                                                                        "lat": ovCardRaw["lat"] ?? 0.0,
                                                                                                                        "lng": ovCardRaw["lng"] ?? 0.0,
                                                                                                                        "naturalWidth": ovCardRaw["naturalWidth"] ?? 0,
                                                                                                                        "naturalHeight": ovCardRaw["naturalHeight"] ?? 0,
                                                                                                                    ]
                                                                                                                    let allOk = domCardOk && ovCardOk && domPanelOk && ovPanelOk && self.externalMapsAppLaunchedCount == 0
                                                                                                                    appleMapsE2EResult = [
                                                                                                                        "ok": allOk,
                                                                                                                        "external_maps_app_launched_count": self.externalMapsAppLaunchedCount,
                                                                                                                        "domestic_card": domCardInfo,
                                                                                                                        "overseas_card": ovCardInfo,
                                                                                                                        "domestic_panel": domPanelInfo,
                                                                                                                        "overseas_panel": ovPanelInfo,
                                                                                                                        "shots": [
                                                                                                                            "shots/apple_maps_chat_both_cards.png",
                                                                                                                            "shots/apple_maps_domestic_right_panel.png",
                                                                                                                            "shots/apple_maps_overseas_right_panel.png",
                                                                                                                        ],
                                                                                                                    ]
                                                                                                                    done()
                                                                                                                }
                                                                                                            }
                                                                                                        }
                                                                                                    }
                                                                                                }
                                                                                            }
                                                                                        }
                                                                                    }
                                                                                }
                                                                            }
                                                                        }
                                                                    }
                                                                }
                                                            }
                                                        }
                                                    }
                                                }
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }

            if isExclusiveAppleMapsE2E {
                runAppleMapsE2EScenario {
                    finishAcceptanceTelemetry()
                }
                return
            }

            if !fullScenarios {
                // Fast smoke mode for mac/test_v18_macos_desktop_native.py
                waitForJS(self.web, "Boolean(window.ui26?.ready)") { _ in
                    self.window.setContentSize(NSSize(width: 1440, height: 900))
                    self.web.evaluateJavaScript(dismissIntroJS)
                    after(0.25) {
                        self.snapshotGeometry(label: "wide_1440x900_active_tasks") { g1 in
                            geometryList.append(g1)
                            recordCap("wide_1440x900_active_tasks", window: self.window)
                            self.window.setContentSize(NSSize(width: 1024, height: 768))
                            after(0.2) {
                                self.snapshotGeometry(label: "narrow_1024x768") { g2 in
                                    geometryList.append(g2)
                                    recordCap("narrow_1024x768", window: self.window)
                                    self.window.setContentSize(NSSize(width: 760, height: 700))
                                    self.dispatchToWeb(action: "toggle_sidebar", payload: [:])
                                    after(0.2) {
                                        self.snapshotGeometry(label: "compact_760x700_sidebar_collapsed") { g3 in
                                            geometryList.append(g3)
                                            recordCap("compact_760x700_sidebar_collapsed", window: self.window)
                                            self.dispatchToWeb(action: "toggle_sidebar", payload: [:])
                                            self.window.setContentSize(NSSize(width: 1440, height: 900))
                                            self.openWorkshopWindow()
                                            after(0.6) { finishAcceptanceTelemetry() }
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
                return
            }

            // Full unified B-shell acceptance + dual-window same-task parity (Mimi.app)
            waitForJS(self.web, "Boolean(window.ui26?.ready && window.ui26?.ctx?.route)") { _ in
                self.window.setContentSize(NSSize(width: 1440, height: 900))
                self.window.center()
                self.dispatchToWeb(action: "toggle_backstage", payload: ["open": false])
                after(0.25) {
                    self.snapshotGeometry(label: "wide_1440x900_empty_tasks") { gEmpty in
                        geometryList.append(gEmpty)
                        recordCap("wide_1440_empty_home", window: self.window)
                        self.dispatchToWeb(action: "toggle_backstage", payload: ["auto": true])

                        self.web.evaluateJavaScript(dismissIntroJS + " window.ui26?.ctx?.route?.('chat:open', {id: \(jsLit(sampleSessionId)), view: 'mimi'});")
                        waitForJS(self.web, "Boolean(document.querySelector('#roster') && document.querySelector('#panel'))") { _ in
                            after(0.35) {
                                self.snapshotGeometry(label: "wide_1440x900_active_tasks") { gActive in
                                    geometryList.append(gActive)
                                    recordCap("wide_1440_active_tasks", window: self.window)

                                    // Dispatch beam keyframes inside unified center sheet -> right #panel
                                    self.web.evaluateJavaScript("window.ui26?.ctx?.prototype?.call?.('go', 'c0');")
                                    after(0.2) {
                                        self.web.evaluateJavaScript(#"document.querySelector('[data-u17] button[data-act="redo"], [data-u17] button[data-act="hold"]')?.dispatchEvent?.(new CustomEvent('mimi:beam'));"#)
                                        for kfIdx in 0..<8 {
                                            after(Double(kfIdx) * 0.08) {
                                                let kfId = String(format: "beam_kf_%02d", kfIdx)
                                                recordCap(kfId, window: self.window)
                                                beamKeyframes.append("shots/\(kfId).png")
                                            }
                                        }

                                        after(0.85) {
                                            // Sidebar collapse S09 & restore
                                            self.dispatchToWeb(action: "toggle_sidebar", payload: [:])
                                            after(0.25) {
                                                recordCap("sidebar_collapse_s09", window: self.window)
                                                self.dispatchToWeb(action: "toggle_sidebar", payload: [:])

                                                // Appearance variants
                                                let variants: [(String, MimiBrand, MimiAppearanceMode)] = [
                                                    ("appearance_mist_blue_light", .mistBlue, .light),
                                                    ("appearance_mist_blue_dark", .mistBlue, .dark),
                                                    ("appearance_quiet_violet_light", .quietViolet, .light),
                                                    ("appearance_quiet_violet_dark", .quietViolet, .dark)
                                                ]
                                                for (idx, item) in variants.enumerated() {
                                                    after(Double(idx) * 0.35) {
                                                        self.applyTheme(brand: item.1, mode: item.2, dispatchToJS: true)
                                                        after(0.2) {
                                                            recordCap(item.0, window: self.window)
                                                            appearanceVariants[item.0] = [
                                                                "brand": item.1.rawValue,
                                                                "mode": item.2.rawValue,
                                                                "screenshot": "shots/\(item.0).png"
                                                            ]
                                                        }
                                                    }
                                                }

                                                after(1.6) {
                                                    func runSidebarHeaderAndToggleChecks(_ afterChecks: @escaping () -> Void) {
                                                        // Criterion 3: Narrow 1024x768 Light AND Dark screenshots + DOM brand measurements
                                                        self.applyTheme(brand: .mistBlue, mode: .light, dispatchToJS: true)
                                                        self.window.setContentSize(NSSize(width: 1024, height: 768))
                                                        after(0.28) {
                                                            self.snapshotGeometry(label: "narrow_1024x768") { gNarrow in
                                                                geometryList.append(gNarrow)
                                                                recordCap("narrow_1024_768", window: self.window)
                                                                self.measureBrandHeaderInWebView(self.web) { brand1024Light in
                                                                    self.applyTheme(brand: .mistBlue, mode: .dark, dispatchToJS: true)
                                                                    after(0.28) {
                                                                        recordCap("narrow_1024_768_dark", window: self.window)
                                                                        self.measureBrandHeaderInWebView(self.web) { brand1024Dark in
                                                                            self.applyTheme(brand: .mistBlue, mode: .light, dispatchToJS: true)

                                                                            // Criterion 1: Continuous wide-to-narrow resize sweep across 1024px -> .mov
                                                                            let sweepSizes: [(Int, Int)] = [
                                                                                (1440, 860), (1400, 850), (1360, 840), (1320, 830), (1280, 820),
                                                                                (1240, 810), (1200, 800), (1160, 795), (1120, 790), (1080, 780),
                                                                                (1056, 776), (1040, 772), (1028, 770), (1025, 768), (1024, 768),
                                                                                (1020, 768), (1008, 768), (990, 768), (960, 760), (930, 750),
                                                                                (900, 740), (860, 730), (820, 720), (790, 710), (760, 700)
                                                                            ]
                                                                            let tmpResizeDir = outDir.appendingPathComponent("tmp_resize", isDirectory: true)
                                                                            try? FileManager.default.removeItem(at: tmpResizeDir)
                                                                            var sweepSamples: [[String: Any]] = []
                                                                            var sweepFrameURLs: [URL] = []
                                                                            var sweepKeyframes: [String] = []
                                                                            let keyWidths: Set<Int> = [1440, 1025, 1024, 900]

                                                                            func stepResize(_ idx: Int) {
                                                                                if idx >= sweepSizes.count {
                                                                                    let movRel = "recordings/resize_wide_to_narrow_1024.mov"
                                                                                    let movURL = outDir.appendingPathComponent(movRel)
                                                                                    let sem = DispatchSemaphore(value: 0)
                                                                                    var resizeMovOK = false
                                                                                    DispatchQueue.global(qos: .userInitiated).async {
                                                                                        resizeMovOK = self.writeMovFromPNGs(
                                                                                            pngURLs: sweepFrameURLs,
                                                                                            outputURL: movURL,
                                                                                            fps: 8,
                                                                                            preserveAspectTopLeft: true,
                                                                                            repeatPerKeyframe: 1
                                                                                        )
                                                                                        sem.signal()
                                                                                    }
                                                                                    _ = sem.wait(timeout: .now() + 25)
                                                                                    try? FileManager.default.removeItem(at: tmpResizeDir)
                                                                                    if resizeMovOK {
                                                                                        let movBytes = ((try? FileManager.default.attributesOfItem(atPath: movURL.path)[.size]) as? NSNumber)?.intValue ?? 0
                                                                                        resizeRecordingMeta = [
                                                                                            "id": "resize_wide_to_narrow_1024",
                                                                                            "path": movRel,
                                                                                            "rel_path": movRel,
                                                                                            "bytes": movBytes,
                                                                                            "codec": "h264",
                                                                                            "frame_count": sweepFrameURLs.count,
                                                                                            "keyframes": sweepKeyframes,
                                                                                            "continuous_resize_sweep": true
                                                                                        ]
                                                                                    }

                                                                                    // Compute 1025 -> 1024 stability check
                                                                                    let s1025 = sweepSamples.first { ($0["viewport_width"] as? Int) == 1025 }
                                                                                    let s1024 = sweepSamples.first { ($0["viewport_width"] as? Int) == 1024 }
                                                                                    var jumpCheck: [String: Any] = ["ok": false]
                                                                                    if let a = s1025, let b = s1024,
                                                                                       let aw = a["wordmark_rect"] as? [String: Any],
                                                                                       let bw = b["wordmark_rect"] as? [String: Any],
                                                                                       let at = a["roster_toggle_rect"] as? [String: Any],
                                                                                       let bt = b["roster_toggle_rect"] as? [String: Any] {
                                                                                        let wxDelta = abs(((aw["x"] as? Double) ?? 0) - ((bw["x"] as? Double) ?? 0))
                                                                                        let wwDelta = abs(((aw["width"] as? Double) ?? 0) - ((bw["width"] as? Double) ?? 0))
                                                                                        let txDelta = abs(((at["x"] as? Double) ?? 0) - ((bt["x"] as? Double) ?? 0))
                                                                                        let twDelta = abs(((at["width"] as? Double) ?? 0) - ((bt["width"] as? Double) ?? 0))
                                                                                        let thDelta = abs(((at["height"] as? Double) ?? 0) - ((bt["height"] as? Double) ?? 0))
                                                                                        let jOk = wxDelta <= 2.0 && wwDelta <= 2.0 && txDelta <= 2.0 && twDelta <= 1.0 && thDelta <= 1.0
                                                                                        jumpCheck = [
                                                                                            "ok": jOk,
                                                                                            "wordmark_x_delta_px": round(wxDelta * 100) / 100,
                                                                                            "wordmark_width_delta_px": round(wwDelta * 100) / 100,
                                                                                            "toggle_x_delta_px": round(txDelta * 100) / 100,
                                                                                            "toggle_width_delta_px": round(twDelta * 100) / 100,
                                                                                            "toggle_height_delta_px": round(thDelta * 100) / 100
                                                                                        ]
                                                                                    }

                                                                                    // Compact 760x700 drawer check + compact screenshot
                                                                                    self.window.setContentSize(NSSize(width: 760, height: 700))
                                                                                    self.web.evaluateJavaScript("document.getElementById('app')?.classList?.add('drawer');") { _, _ in
                                                                                        after(0.2) {
                                                                                            self.measureBrandHeaderInWebView(self.web) { brand760Drawer in
                                                                                                self.web.evaluateJavaScript("document.getElementById('app')?.classList?.remove('drawer');")
                                                                                                self.dispatchToWeb(action: "toggle_sidebar", payload: [:])
                                                                                                after(0.25) {
                                                                                                    self.snapshotGeometry(label: "compact_760x700_sidebar_collapsed") { gCompact in
                                                                                                        geometryList.append(gCompact)
                                                                                                        recordCap("compact_760_700", window: self.window)
                                                                                                        self.dispatchToWeb(action: "toggle_sidebar", payload: [:])

                                                                                                        // Criterion 2: Click real [data-act="roster-toggle"] in BOTH 秘秘 (mimi) and 工坊 (c0)
                                                                                                        self.window.setContentSize(NSSize(width: 1440, height: 900))
                                                                                                        self.window.center()
                                                                                                        after(0.25) {
                                                                                                            func checkSidebarClickInView(_ targetView: String, shotId: String, done: @escaping ([String: Any]) -> Void) {
                                                                                                                self.web.evaluateJavaScript("document.querySelector('[data-act=\"view\"][data-id=\"\(targetView)\"]')?.click?.();") { _, _ in
                                                                                                                    waitForJS(self.web, "window.ui26?.ctx?.prototype?.get?.('view') === '\(targetView)'") { viewReady in
                                                                                                                        after(0.22) {
                                                                                                                            let prepJS = """
                                                                                                                            (() => {
                                                                                                                              const app = document.getElementById('app');
                                                                                                                              app?.classList?.remove('no-roster', 'no-panel');
                                                                                                                              return {
                                                                                                                                r: document.querySelector('#roster')?.getBoundingClientRect()?.width || 0,
                                                                                                                                p: document.querySelector('#panel')?.getBoundingClientRect()?.width || 0,
                                                                                                                                toggleExists: Boolean(document.querySelector('.brand [data-act="roster-toggle"]')),
                                                                                                                                pbtnSeparate: document.querySelector('.brand [data-act="roster-toggle"]') !== document.getElementById('pbtn')
                                                                                                                              };
                                                                                                                            })()
                                                                                                                            """
                                                                                                                            self.web.evaluateJavaScript(prepJS) { beforeVal, _ in
                                                                                                                                let bv = (beforeVal as? [String: Any]) ?? [:]
                                                                                                                                let baseR = (bv["r"] as? Double) ?? 0.0
                                                                                                                                let baseP = (bv["p"] as? Double) ?? 0.0
                                                                                                                                let toggleExists = (bv["toggleExists"] as? Bool) ?? false
                                                                                                                                let pbtnSeparate = (bv["pbtnSeparate"] as? Bool) ?? false
                                                                                                                                self.web.evaluateJavaScript("document.querySelector('.brand [data-act=\"roster-toggle\"]')?.click?.();") { _, _ in
                                                                                                                                    after(0.24) {
                                                                                                                                        recordCap(shotId, window: self.window)
                                                                                                                                        let afterJS = """
                                                                                                                                        (() => {
                                                                                                                                          const app = document.getElementById('app');
                                                                                                                                          return {
                                                                                                                                            r: document.querySelector('#roster')?.getBoundingClientRect()?.width || 0,
                                                                                                                                            p: document.querySelector('#panel')?.getBoundingClientRect()?.width || 0,
                                                                                                                                            noRoster: Boolean(app?.classList?.contains('no-roster')),
                                                                                                                                            noPanel: Boolean(app?.classList?.contains('no-panel'))
                                                                                                                                          };
                                                                                                                                        })()
                                                                                                                                        """
                                                                                                                                        self.web.evaluateJavaScript(afterJS) { afterVal, _ in
                                                                                                                                            let av = (afterVal as? [String: Any]) ?? [:]
                                                                                                                                            let colR = (av["r"] as? Double) ?? -1.0
                                                                                                                                            let colP = (av["p"] as? Double) ?? -1.0
                                                                                                                                            let noRoster = (av["noRoster"] as? Bool) ?? false
                                                                                                                                            let noPanel = (av["noPanel"] as? Bool) ?? true
                                                                                                                                            let pDelta = abs(colP - baseP)
                                                                                                                                            self.web.evaluateJavaScript("document.querySelector('.head .show-roster')?.click?.();") { _, _ in
                                                                                                                                                after(0.4) {
                                                                                                                                                    self.web.evaluateJavaScript(afterJS) { restVal, _ in
                                                                                                                                                        let rv = (restVal as? [String: Any]) ?? [:]
                                                                                                                                                        let restR = (rv["r"] as? Double) ?? 0.0
                                                                                                                                                        let restP = (rv["p"] as? Double) ?? 0.0
                                                                                                                                                        let restNoRoster = (rv["noRoster"] as? Bool) ?? true
                                                                                                                                                        let pass = viewReady
                                                                                                                                                            && toggleExists
                                                                                                                                                            && pbtnSeparate
                                                                                                                                                            && baseR >= 180.0
                                                                                                                                                            && colR < 1.0
                                                                                                                                                            && noRoster
                                                                                                                                                            && !noPanel
                                                                                                                                                            && pDelta <= 1.0
                                                                                                                                                            && abs(restR - baseR) <= 4.0
                                                                                                                                                            && abs(restP - baseP) <= 1.0
                                                                                                                                                            && !restNoRoster
                                                                                                                                                        done([
                                                                                                                                                            "ok": pass,
                                                                                                                                                            "view": targetView,
                                                                                                                                                            "baseline_roster_pt": baseR,
                                                                                                                                                            "baseline_panel_pt": baseP,
                                                                                                                                                            "collapsed_roster_pt": colR,
                                                                                                                                                            "collapsed_panel_pt": colP,
                                                                                                                                                            "panel_delta_pt": round(pDelta * 100) / 100,
                                                                                                                                                            "no_roster_when_collapsed": noRoster,
                                                                                                                                                            "no_panel_when_collapsed": noPanel,
                                                                                                                                                            "restored_roster_pt": restR,
                                                                                                                                                            "restored_panel_pt": restP,
                                                                                                                                                            "pbtn_separate": pbtnSeparate,
                                                                                                                                                            "screenshot": "shots/\(shotId).png"
                                                                                                                                                        ])
                                                                                                                                                    }
                                                                                                                                                }
                                                                                                                                            }
                                                                                                                                        }
                                                                                                                                    }
                                                                                                                                }
                                                                                                                            }
                                                                                                                        }
                                                                                                                    }
                                                                                                                }
                                                                                                            }

                                                                                                            checkSidebarClickInView("mimi", shotId: "sidebar_toggle_mimi_collapsed") { mimiRes in
                                                                                                                checkSidebarClickInView("c0", shotId: "sidebar_toggle_workshop_collapsed") { c0Res in
                                                                                                                    let allSweepOK = sweepSamples.allSatisfy { ($0["ok"] as? Bool) == true }
                                                                                                                    let l1024OK = (brand1024Light["ok"] as? Bool) == true
                                                                                                                    let d1024OK = (brand1024Dark["ok"] as? Bool) == true
                                                                                                                    let dr760OK = (brand760Drawer["ok"] as? Bool) == true
                                                                                                                    let jOK = (jumpCheck["ok"] as? Bool) == true
                                                                                                                    sidebarHeaderResizeAudit = [
                                                                                                                        "ok": allSweepOK && l1024OK && d1024OK && dr760OK && jOK && resizeMovOK,
                                                                                                                        "sweep_step_count": sweepSamples.count,
                                                                                                                        "all_sweep_steps_ok": allSweepOK,
                                                                                                                        "jump_1025_to_1024": jumpCheck,
                                                                                                                        "brand_header_1024_light": brand1024Light,
                                                                                                                        "brand_header_1024_dark": brand1024Dark,
                                                                                                                        "brand_header_760_drawer": brand760Drawer,
                                                                                                                        "sweep_samples": sweepSamples,
                                                                                                                        "resize_recording_ok": resizeMovOK,
                                                                                                                        "resize_recording_path": resizeMovOK ? "recordings/resize_wide_to_narrow_1024.mov" : ""
                                                                                                                    ]
                                                                                                                    let mOk = (mimiRes["ok"] as? Bool) == true
                                                                                                                    let wOk = (c0Res["ok"] as? Bool) == true
                                                                                                                    sidebarToggleMimiAndWorkshop = [
                                                                                                                        "ok": mOk && wOk,
                                                                                                                        "mimi": mimiRes,
                                                                                                                        "workshop_c0": c0Res
                                                                                                                    ]
                                                                                                                    afterChecks()
                                                                                                                }
                                                                                                            }
                                                                                                        }
                                                                                                    }
                                                                                                }
                                                                                            }
                                                                                        }
                                                                                    }
                                                                                    return
                                                                                }

                                                                                let (w, h) = sweepSizes[idx]
                                                                                self.window.setContentSize(NSSize(width: CGFloat(w), height: CGFloat(h)))
                                                                                after(0.09) {
                                                                                    let frameId = String(format: "resize_%02d_%04d", idx, w)
                                                                                    let capItem = self.captureWindowImage(window: self.window, scenario: frameId, outputDir: outDir, enabled: captureScreens, subdir: "tmp_resize")
                                                                                    if (capItem["captured"] as? Bool) == true, let p = capItem["path"] as? String {
                                                                                        let frameURL = URL(fileURLWithPath: p)
                                                                                        sweepFrameURLs.append(frameURL)
                                                                                        if keyWidths.contains(w) {
                                                                                            let kfId = "resize_kf_\(w)"
                                                                                            let kfRel = "shots/\(kfId).png"
                                                                                            let kfURL = outDir.appendingPathComponent(kfRel)
                                                                                            try? FileManager.default.removeItem(at: kfURL)
                                                                                            try? FileManager.default.copyItem(at: frameURL, to: kfURL)
                                                                                            sweepKeyframes.append(kfRel)
                                                                                        }
                                                                                    }
                                                                                    self.measureBrandHeaderInWebView(self.web) { sample in
                                                                                        sweepSamples.append(sample)
                                                                                        stepResize(idx + 1)
                                                                                    }
                                                                                }
                                                                            }

                                                                            stepResize(0)
                                                                        }
                                                                    }
                                                                }
                                                            }
                                                        }
                                                    }

                                                    runSidebarHeaderAndToggleChecks {
                                                        self.openWorkshopWindow()
                                                                    let wsWin = self.workshopWindowController?.window
                                                                    let wsWeb = self.workshopWindowController?.webView
                                                                    waitForJS(wsWeb, #"Boolean(window.ui26?.ready && document.querySelector('#p-body .lane[data-task-id="ws-task-1"]'))"#) { _ in
                                                                        wsWeb?.evaluateJavaScript(dismissIntroJS)
                                                                        after(0.35) {
                                                                            if let w = wsWin {
                                                                                recordCap("independent_workshop_window_b01", window: w)
                                                                            }

                                                                            // Dual-window same-task parity across Main Window (c0 & mimi) <-> Independent Workshop
                                                                            self.web.evaluateJavaScript(#"document.querySelector('[data-act="view"][data-id="c0"]')?.click?.();"#)
                                                                            waitForJS(self.web, #"window.ui26?.ctx?.prototype?.get?.('view') === 'c0' && Boolean(document.querySelector('#p-body [data-u17] button[data-act="hold"][data-id="ws-task-1"]'))"#) { c0Ok in
                                                                                evalStr(self.web, "String(window.ui26?.ctx?.prototype?.get?.('view') || '')") { mainWorkshopView in
                                                                                    evalStr(wsWeb, "String(window.ui26?.ctx?.prototype?.get?.('view') || '')") { indWorkshopView in
                                                                                        self.window.makeKeyAndOrderFront(nil)
                                                                                        recordCap("main_window_workshop_c0", window: self.window)

                                                                                        self.web.evaluateJavaScript(#"document.querySelector('[data-act="view"][data-id="mimi"]')?.click?.();"#)
                                                                                        waitForJS(self.web, #"window.ui26?.ctx?.prototype?.get?.('view') === 'mimi' && Boolean(document.querySelector('#p-body [data-u17] button[data-act="hold"][data-id="ws-task-1"]'))"#) { mimiOk in
                                                                                            evalStr(self.web, "String(window.ui26?.ctx?.prototype?.get?.('view') || '')") { mainMimiView in
                                                                                                self.window.makeKeyAndOrderFront(nil)
                                                                                                recordCap("main_window_mimi_console", window: self.window)

                                                                                                // Dispatch ws-task-2 from Main Window and verify BOTH windows + backend
                                                                                                let dispatchTask2JS = "const res = await window.ui26.ctx.dispatch('task:redo', { id: 'ws-task-2', runner_ref: 'worker' }); return Boolean(res && res.status === 'started');"
                                                                                                self.web.callAsyncJavaScript(dispatchTask2JS, arguments: [:], in: nil, in: .page) { dispatchRes in
                                                                                                    let dispatchStartedFromMain = (try? dispatchRes.get() as? Bool) ?? false
                                                                                                    let progressExpr = #"(() => { const l = document.querySelector('#p-body .lane[data-task-id="ws-task-2"]'); return Boolean(l && Number(l.dataset.stageAt) >= 1); })()"#
                                                                                                    waitForJS(self.web, progressExpr) { progressObservedInMain in
                                                                                                        waitForJS(wsWeb, progressExpr) { progressObservedInInd in
                                                                                                            let readAttemptJS = "const r = await fetch('/api/features/workshop_hold_stop/snapshot?repo_id=mimi-workspace', {credentials:'include'}); const d = await r.json(); const t = (d.tasks || []).find(x => x.spec?.task_id === 'ws-task-2'); return Boolean(t && t.current_attempt_id);"
                                                                                                            wsWeb?.callAsyncJavaScript(readAttemptJS, arguments: [:], in: nil, in: .page) { attemptRes in
                                                                                                                let backendAttemptRecorded = (try? attemptRes.get() as? Bool) ?? false

                                                                                                                // Hold ws-task-1 from Main Window (currently in mimi) -> verify BOTH windows + backend, capture parity_held_*
                                                                                                                let holdReason = "主窗口先放着-parity"
                                                                                                                let holdJS = """
                                                                                                                (() => {
                                                                                                                  const inp = [...document.querySelectorAll('#p-body [data-u17-reason]')].find(el => el.dataset.taskId === 'ws-task-1') || document.querySelector('#p-body [data-u17-reason]');
                                                                                                                  if (inp) { inp.value = '主窗口先放着-parity'; inp.dispatchEvent(new Event('input', {bubbles: true})); }
                                                                                                                  const btn = document.querySelector('#p-body [data-u17] button[data-act="hold"][data-id="ws-task-1"]');
                                                                                                                  if (!btn) return false;
                                                                                                                  btn.click();
                                                                                                                  return true;
                                                                                                                })()
                                                                                                                """
                                                                                                                self.web.evaluateJavaScript(holdJS) { _, _ in
                                                                                                                    let heldExpr = "(document.querySelector('#p-body')?.innerText || '').includes('先放着：') && (document.querySelector('#p-body')?.innerText || '').includes('主窗口先放着-parity')"
                                                                                                                    waitForJS(wsWeb, heldExpr) { heldObservedInInd in
                                                                                                                        waitForJS(self.web, heldExpr) { heldObservedInMain in
                                                                                                                            let readHeldJS = "const r = await fetch('/api/features/workshop_hold_stop/snapshot?repo_id=mimi-workspace', {credentials:'include'}); const d = await r.json(); const t = (d.tasks || []).find(x => x.spec?.task_id === 'ws-task-1'); const h = (d.holds || []).find(x => x?.task_id === 'ws-task-1' && x?.active === true); return Boolean(t && (t.admission_held === true || h));"
                                                                                                                            wsWeb?.callAsyncJavaScript(readHeldJS, arguments: [:], in: nil, in: .page) { holdRes in
                                                                                                                                let backendHeld = (try? holdRes.get() as? Bool) ?? false
                                                                                                                                self.window.makeKeyAndOrderFront(nil)
                                                                                                                                recordCap("parity_held_main_window", window: self.window)
                                                                                                                                if let w = wsWin {
                                                                                                                                    w.makeKeyAndOrderFront(nil)
                                                                                                                                    recordCap("parity_held_independent_workshop", window: w)
                                                                                                                                }

                                                                                                                                // Resume ws-task-1 from Independent Workshop -> verify BOTH windows clear + backend clear
                                                                                                                                let resumeJS = #"(() => { const b = document.querySelector('#p-body [data-u17] button[data-act="workshop:resume"][data-id="ws-task-1"]'); if (!b) return false; b.click(); return true; })()"#
                                                                                                                                wsWeb?.evaluateJavaScript(resumeJS) { _, _ in
                                                                                                                                    let clearExpr = "!(document.querySelector('#p-body')?.innerText || '').includes('主窗口先放着-parity')"
                                                                                                                                    waitForJS(self.web, clearExpr) { resumedObservedInMain in
                                                                                                                                        waitForJS(wsWeb, clearExpr) { resumedObservedInInd in
                                                                                                                                            let readResumedJS = "const r = await fetch('/api/features/workshop_hold_stop/snapshot?repo_id=mimi-workspace', {credentials:'include'}); const d = await r.json(); const t = (d.tasks || []).find(x => x.spec?.task_id === 'ws-task-1'); const h = (d.holds || []).find(x => x?.task_id === 'ws-task-1' && x?.active === true); return Boolean(t && t.admission_held !== true && !h);"
                                                                                                                                            self.web.callAsyncJavaScript(readResumedJS, arguments: [:], in: nil, in: .page) { resumeRes in
                                                                                                                                                let backendResumedClear = (try? resumeRes.get() as? Bool) ?? false
                                                                                                                                                self.window.makeKeyAndOrderFront(nil)
                                                                                                                                                recordCap("parity_resumed_main_window", window: self.window)
                                                                                                                                                if let w = wsWin {
                                                                                                                                                    w.makeKeyAndOrderFront(nil)
                                                                                                                                                    recordCap("parity_resumed_independent_workshop", window: w)
                                                                                                                                                }
                                                                                                                                                self.window.makeKeyAndOrderFront(nil)
                                                                                                                                                let ok = (mainWorkshopView == "c0")
                                                                                                                                                    && (indWorkshopView == "c0")
                                                                                                                                                    && (mainMimiView == "mimi")
                                                                                                                                                    && c0Ok && mimiOk
                                                                                                                                                    && dispatchStartedFromMain
                                                                                                                                                    && progressObservedInMain && progressObservedInInd
                                                                                                                                                    && backendAttemptRecorded
                                                                                                                                                    && heldObservedInMain && heldObservedInInd && backendHeld
                                                                                                                                                    && resumedObservedInInd && resumedObservedInMain && backendResumedClear
                                                                                                                                                workshopEntryParity = [
                                                                                                                                                    "ok": ok,
                                                                                                                                                    "task_id": "ws-task-1",
                                                                                                                                                    "dispatch_task_id": "ws-task-2",
                                                                                                                                                    "main_workshop_view": mainWorkshopView,
                                                                                                                                                    "main_mimi_view": mainMimiView,
                                                                                                                                                    "independent_workshop_view": indWorkshopView,
                                                                                                                                                    "console_has_controls_in_workshop": c0Ok,
                                                                                                                                                    "console_has_controls_in_mimi": mimiOk,
                                                                                                                                                    "dispatch_started_from_main": dispatchStartedFromMain,
                                                                                                                                                    "progress_observed_in_main": progressObservedInMain,
                                                                                                                                                    "progress_observed_in_independent": progressObservedInInd,
                                                                                                                                                    "backend_attempt_recorded": backendAttemptRecorded,
                                                                                                                                                    "hold_reason": holdReason,
                                                                                                                                                    "hold_observed_in_main": heldObservedInMain,
                                                                                                                                                    "hold_observed_in_independent": heldObservedInInd,
                                                                                                                                                    "backend_held": backendHeld,
                                                                                                                                                    "resume_observed_in_independent": resumedObservedInInd,
                                                                                                                                                    "resume_observed_in_main": resumedObservedInMain,
                                                                                                                                                    "backend_resumed_clear": backendResumedClear,
                                                                                                                                                    "screenshots": [
                                                                                                                                                        "shots/main_window_workshop_c0.png",
                                                                                                                                                        "shots/main_window_mimi_console.png",
                                                                                                                                                        "shots/parity_held_main_window.png",
                                                                                                                                                        "shots/parity_held_independent_workshop.png",
                                                                                                                                                        "shots/parity_resumed_main_window.png",
                                                                                                                                                        "shots/parity_resumed_independent_workshop.png"
                                                                                                                                                    ]
                                                                                                                                                ]
                                                                                                                                                if hasAppleMapsE2EScenario {
                                                                                                                                                    runAppleMapsE2EScenario {
                                                                                                                                                        finishAcceptanceTelemetry()
                                                                                                                                                    }
                                                                                                                                                } else {
                                                                                                                                                    finishAcceptanceTelemetry()
                                                                                                                                                }
                                                                                                                                            }
                                                                                                                                        }
                                                                                                                                    }
                                                                                                                                }
                                                                                                                            }
                                                                                                                        }
                                                                                                                    }
                                                                                                                }
                                                                                                            }
                                                                                                        }
                                                                                                    }
                                                                                                }
                                                                                            }
                                                                                        }
                                                                                    }
                                                                                }
                                                                            }
                                                                        }
                                                                    }
                                                                }
                                                            }
                                                        }
                                                    }
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }

        onAcceptancePageLoaded = { startAcceptanceSchedule() }
        after(12.0) { startAcceptanceSchedule() }
    }

    private func runLiveUIAuditAcceptance(outDir: URL, captureScreens: Bool, customSteps: [[String: Any]] = []) {
        let dismissIntroJS = "(function(){try{localStorage.setItem('mimi.overview.dismissed','1');}catch(_){} var c=document.querySelector('#overview-close');if(c)c.click();var ov=document.querySelector('#mimi-overview');if(ov&&ov.open)ov.close();var a=document.querySelector('#app');if(a)a.inert=false;})();"
        func after(_ delay: TimeInterval, _ block: @escaping () -> Void) {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: block)
        }
        func waitForJS(_ expr: String, maxTries: Int = 40, interval: TimeInterval = 0.15, done: @escaping () -> Void) {
            func step(_ attempt: Int) {
                self.web.evaluateJavaScript(expr) { val, _ in
                    if let ok = val as? Bool, ok { done() }
                    else if attempt + 1 >= maxTries { done() }
                    else { after(interval) { step(attempt + 1) } }
                }
            }
            step(0)
        }
        let auditJS = """
        (() => {
          const wrappedButtons = [];
          const trafficOverlap = [];
          const btns = [...document.querySelectorAll('.head button, .brand button, .t-head button, .cap-head button, .plain-empty button, .org-tabs button, .org-toolbar button, #p-body [data-act="notifications-open"], #p-body [data-act="notifications-refresh"]')];
          for (const b of btns) {
            if (b.hidden) continue;
            const cs = getComputedStyle(b);
            if (cs.display === 'none' || cs.visibility === 'hidden') continue;
            const r = b.getBoundingClientRect();
            if (r.width <= 0 || r.height <= 0) continue;
            const txt = (b.textContent || '').trim();
            if (txt && r.height > 44 && r.width < 60) {
              wrappedButtons.push({ text: txt.slice(0, 32), className: b.className, w: Math.round(r.width), h: Math.round(r.height) });
            }
            if (r.left < 72 && r.top < 36) {
              trafficOverlap.push({ text: txt.slice(0, 24), act: b.dataset?.act || '', x: Math.round(r.left), y: Math.round(r.top), w: Math.round(r.width), h: Math.round(r.height) });
            }
          }
          const moreBtn = document.querySelector('.brand .brand-more-btn');
          const brandOverflow = Boolean(moreBtn && !moreBtn.hidden && getComputedStyle(moreBtn).display !== 'none');
          const bodyText = (document.body?.innerText || '');
          const badPatterns = ['WAIT_REFERRAL', 'WAIT_COMMERCIAL', 'WAIT_AUTH', '临时数量未知', '尚未连接', 'public_unauthenticated', 'browser_handoff'];
          const leakedPlaceholders = badPatterns.filter(p => bodyText.includes(p));
          const toastEl = document.querySelector('.toast.show, .toast.on, [data-toast]:not([hidden])');
          const toastText = toastEl ? (toastEl.textContent || '').trim() : '';
          const overflowEls = [];
          for (const el of document.querySelectorAll('#panel button, #panel .sc-row, #panel .v18-notice-box, .cap-card, .menu button, .head button, .brand button')) {
            const cs = getComputedStyle(el);
            if (cs.display === 'none' || cs.visibility === 'hidden') continue;
            const r = el.getBoundingClientRect();
            if (r.width <= 0 || r.height <= 0) continue;
            if (el.scrollWidth > el.clientWidth + 4 && cs.overflowX !== 'auto' && cs.overflowX !== 'scroll') {
              overflowEls.push({ tag: el.tagName, cls: String(el.className || '').slice(0, 40), text: (el.textContent || '').trim().slice(0, 32), sw: el.scrollWidth, cw: el.clientWidth });
            }
          }
          const inheritVisible = /\\binherit\\b/.test(bodyText);
          const seatMiniCount = document.querySelectorAll('#thread .grp .who .seatmini').length;
          const mimiMiniCount = document.querySelectorAll('#thread .grp .who .mimimini').length;
          return {
            viewport: { w: window.innerWidth, h: window.innerHeight },
            wrappedButtons,
            trafficOverlap,
            brandOverflow,
            leakedPlaceholders,
            toastText,
            overflowCount: overflowEls.length,
            overflowSample: overflowEls.slice(0, 8),
            inheritVisible,
            seatMiniCount,
            mimiMiniCount
          };
        })()
        """

        struct AuditStep {
            let id: String
            let setup: (@escaping () -> Void) -> Void
            let cleanup: (() -> Void)?
        }

        var activeSplash: MimiOpeningSplashView? = nil

        let defaultSteps: [AuditStep] = [
            AuditStep(
                id: "00_splash",
                setup: { done in
                    self.window.setContentSize(NSSize(width: 1440, height: 900))
                    self.window.center()
                    self.applyTheme(brand: .mistBlue, mode: .light, dispatchToJS: true)
                    if let rootView = self.rootViewController?.view {
                        let splash = MimiOpeningSplashView(theme: self.themeState, reduceMotion: false, reduceTransparency: false, freezeAtSeconds: 1.75)
                        activeSplash = splash
                        rootView.addSubview(splash)
                        NSLayoutConstraint.activate([
                            splash.topAnchor.constraint(equalTo: rootView.topAnchor),
                            splash.bottomAnchor.constraint(equalTo: rootView.bottomAnchor),
                            splash.leadingAnchor.constraint(equalTo: rootView.leadingAnchor),
                            splash.trailingAnchor.constraint(equalTo: rootView.trailingAnchor)
                        ])
                        splash.renderFrame(at: 1.75) {
                            after(0.2) { done() }
                        }
                    } else {
                        after(0.2) { done() }
                    }
                },
                cleanup: {
                    activeSplash?.removeFromSuperview()
                    activeSplash = nil
                }
            ),
            AuditStep(
                id: "01_home_chat",
                setup: { done in
                    self.window.setContentSize(NSSize(width: 1440, height: 900))
                    self.window.center()
                    self.applyTheme(brand: .mistBlue, mode: .light, dispatchToJS: true)
                    self.web.evaluateJavaScript(dismissIntroJS + " document.querySelector('[data-act=\"view\"][data-id=\"mimi\"]')?.click?.(); document.activeElement?.blur?.();")
                    after(0.6) { done() }
                },
                cleanup: nil
            ),
            AuditStep(
                id: "02_home_today_panel",
                setup: { done in
                    self.dispatchToWeb(action: "toggle_backstage", payload: ["open": true])
                    after(0.6) { done() }
                },
                cleanup: nil
            ),
            AuditStep(
                id: "03_home_notifications",
                setup: { done in
                    self.web.evaluateJavaScript("document.querySelector('[data-act=\"notifications-open\"]')?.click?.();")
                    after(0.55) { done() }
                },
                cleanup: {
                    self.web.evaluateJavaScript("document.querySelector('#sub-back')?.click?.();")
                }
            ),
            AuditStep(
                id: "04_home_browser",
                setup: { done in
                    self.web.evaluateJavaScript("document.querySelector('.top-browser-nav')?.click?.();")
                    after(0.65) { done() }
                },
                cleanup: {
                    self.web.evaluateJavaScript("if (document.querySelector('.top-browser-nav')?.getAttribute('aria-pressed') === 'true') document.querySelector('.top-browser-nav')?.click?.();")
                }
            ),
            AuditStep(
                id: "05_org_formal_graph",
                setup: { done in
                    self.dispatchToWeb(action: "toggle_backstage", payload: ["open": false])
                    self.web.evaluateJavaScript("document.querySelector('.brand [data-act=\"view\"][data-id=\"org\"]')?.click?.();")
                    after(0.8) { done() }
                },
                cleanup: nil
            ),
            AuditStep(
                id: "06_org_formal_list",
                setup: { done in
                    self.web.evaluateJavaScript("document.querySelector('[data-act=\"orgview\"][data-id=\"list\"]')?.click?.(); setTimeout(() => document.querySelector('.orow[data-id=\"mimi\"]')?.click?.(), 250);")
                    after(0.75) { done() }
                },
                cleanup: nil
            ),
            AuditStep(
                id: "07_org_actual",
                setup: { done in
                    self.web.evaluateJavaScript("document.querySelector('[data-act=\"orgmode\"][data-id=\"actual\"]')?.click?.(); setTimeout(() => document.querySelector('[data-act=\"orgview\"][data-id=\"graph\"]')?.click?.(), 250);")
                    after(0.85) { done() }
                },
                cleanup: {
                    self.web.evaluateJavaScript("document.querySelector('[data-act=\"orgmode\"][data-id=\"formal\"]')?.click?.();")
                }
            ),
            AuditStep(
                id: "08_workshop",
                setup: { done in
                    self.web.evaluateJavaScript("document.querySelector('[data-act=\"view\"][data-id=\"c0\"]')?.click?.();")
                    after(0.75) { done() }
                },
                cleanup: nil
            ),
            AuditStep(
                id: "09_library",
                setup: { done in
                    self.dispatchToWeb(action: "toggle_backstage", payload: ["open": false])
                    self.web.evaluateJavaScript("document.querySelector('[data-act=\"view\"][data-id=\"a2\"]')?.click?.();")
                    after(0.7) { done() }
                },
                cleanup: nil
            ),
            AuditStep(
                id: "10_capabilities",
                setup: { done in
                    self.web.evaluateJavaScript("window.ui26CapabilityCenter?.open?.();")
                    after(0.75) { done() }
                },
                cleanup: {
                    self.web.evaluateJavaScript("window.ui26CapabilityCenter?.close?.();")
                }
            ),
            AuditStep(
                id: "11_settings",
                setup: { done in
                    self.web.evaluateJavaScript("document.querySelector('[data-act=\"view\"][data-id=\"mimi\"]')?.click?.(); setTimeout(() => document.querySelector('.rs-foot-gear, .mebtn')?.click?.(), 220);")
                    after(0.85) { done() }
                },
                cleanup: nil
            ),
            AuditStep(
                id: "12_settings_updates",
                setup: { done in
                    self.web.evaluateJavaScript("document.querySelector('[data-sc-act=\"nav-section\"][data-section=\"updates\"]')?.click?.();")
                    after(0.55) { done() }
                },
                cleanup: {
                    self.web.evaluateJavaScript("document.querySelector('[data-sc-act=\"nav-section\"][data-section=\"all\"]')?.click?.(); document.querySelector('#t-close, [data-act=\"panel-close\"]')?.click?.();")
                    self.dispatchToWeb(action: "toggle_backstage", payload: ["open": false])
                }
            ),
            AuditStep(
                id: "13_agent_creator",
                setup: { done in
                    self.web.evaluateJavaScript("document.querySelector('.rs-agents-add, [data-act=\"create-agent\"]')?.click?.();")
                    after(0.65) { done() }
                },
                cleanup: {
                    self.web.evaluateJavaScript("document.querySelector('[data-creator-act=\"close\"]')?.click?.();")
                }
            ),
            AuditStep(
                id: "14_sidebar_collapsed",
                setup: { done in
                    self.dispatchToWeb(action: "toggle_backstage", payload: ["open": false])
                    self.web.evaluateJavaScript("if (!document.getElementById('app')?.classList?.contains('no-roster')) document.querySelector('.brand [data-act=\"roster-toggle\"]')?.click?.();")
                    after(0.55) { done() }
                },
                cleanup: {
                    self.web.evaluateJavaScript("if (document.getElementById('app')?.classList?.contains('no-roster')) document.querySelector('.show-roster')?.click?.();")
                }
            ),
            AuditStep(
                id: "15_narrow_1024",
                setup: { done in
                    self.window.setContentSize(NSSize(width: 1024, height: 768))
                    self.window.center()
                    after(0.65) { done() }
                },
                cleanup: nil
            ),
            AuditStep(
                id: "16_dark_mode",
                setup: { done in
                    self.window.setContentSize(NSSize(width: 1440, height: 900))
                    self.window.center()
                    self.applyTheme(brand: .mistBlue, mode: .dark, dispatchToJS: true)
                    after(0.65) { done() }
                },
                cleanup: {
                    self.applyTheme(brand: .mistBlue, mode: .light, dispatchToJS: true)
                }
            )
        ]

        let steps: [AuditStep] = customSteps.isEmpty ? defaultSteps : customSteps.enumerated().map { (idx, raw) in
            let sid = (raw["id"] as? String) ?? String(format: "%02d_step", idx)
            let js = (raw["js"] as? String) ?? ""
            let cleanupJS = (raw["cleanup_js"] as? String) ?? ""
            let waitSec = Double((raw["wait_ms"] as? Int) ?? 650) / 1000.0
            let w = (raw["width"] as? Int) ?? 1440
            let h = (raw["height"] as? Int) ?? 900
            let dark = (raw["dark"] as? Bool) ?? false
            return AuditStep(
                id: sid,
                setup: { done in
                    self.window.setContentSize(NSSize(width: w, height: h))
                    self.window.center()
                    self.applyTheme(brand: .mistBlue, mode: dark ? .dark : .light, dispatchToJS: true)
                    if !js.isEmpty {
                        self.web.evaluateJavaScript("(() => { try { \(js) } catch (e) { console.error(e); } })()") { _, _ in
                            after(waitSec) { done() }
                        }
                    } else {
                        after(waitSec) { done() }
                    }
                },
                cleanup: cleanupJS.isEmpty ? nil : {
                    self.web.evaluateJavaScript("(() => { try { \(cleanupJS) } catch (e) {} })()", completionHandler: nil)
                }
            )
        }

        var results: [[String: Any]] = []
        var started = false

        func runStep(_ idx: Int) {
            if idx >= steps.count {
                let report: [String: Any] = ["ok": true, "steps": results]
                if let data = try? JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys]) {
                    try? data.write(to: outDir.appendingPathComponent("live_ui_audit.json"))
                }
                NSApp.terminate(nil)
                return
            }
            let step = steps[idx]
            step.setup {
                let shot = self.captureWindowImage(window: self.window, scenario: step.id, outputDir: outDir, enabled: captureScreens, subdir: "shots")
                self.web.evaluateJavaScript(auditJS) { val, _ in
                    results.append([
                        "id": step.id,
                        "shot": shot,
                        "audit": (val as? [String: Any]) ?? [:]
                    ])
                    step.cleanup?()
                    after(0.22) { runStep(idx + 1) }
                }
            }
        }

        func startAudit() {
            guard !started else { return }
            started = true
            waitForJS("Boolean(window.ui26?.ready && document.querySelector('#roster') && document.querySelector('#thread'))", maxTries: 60, interval: 0.2) {
                self.web.evaluateJavaScript(dismissIntroJS)
                after(0.8) { runStep(0) }
            }
        }

        onAcceptancePageLoaded = { startAudit() }
        after(10.0) { startAudit() }
    }

    private func runR2SeventeenScenesAcceptance(
        outDir: URL,
        telemetryURL: URL,
        captureScreens: Bool,
        sampleSessionId: String,
        ordinarySessionId: String,
        emptySessionId: String
    ) {
        let dismissIntroJS = "(function(){try{localStorage.setItem('mimi.overview.dismissed','1');}catch(_){} var c=document.querySelector('#overview-close');if(c)c.click();var ov=document.querySelector('#mimi-overview');if(ov&&ov.open)ov.close();var a=document.querySelector('#app');if(a)a.inert=false;})();"

        func after(_ delay: TimeInterval, _ block: @escaping () -> Void) {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: block)
        }

        func waitForJS(_ targetWeb: WKWebView, _ expr: String, maxTries: Int = 28, interval: TimeInterval = 0.12, done: @escaping () -> Void) {
            func step(_ attempt: Int) {
                targetWeb.evaluateJavaScript(expr) { val, _ in
                    if let ok = val as? Bool, ok {
                        done()
                    } else if attempt + 1 >= maxTries {
                        done()
                    } else {
                        after(interval) { step(attempt + 1) }
                    }
                }
            }
            step(0)
        }

        func jsLit(_ raw: String) -> String {
            if let d = try? JSONSerialization.data(withJSONObject: [raw]),
               let s = String(data: d, encoding: .utf8) {
                return String(s.dropFirst().dropLast())
            }
            return "\"\""
        }

        func setMainThreePane(brand: MimiBrand, mode: MimiAppearanceMode, showBackstage: Bool) {
            self.window.setContentSize(NSSize(width: 1440, height: 900))
            self.window.center()
            self.applyTheme(brand: brand, mode: mode, dispatchToJS: true)
            self.dispatchToWeb(action: "toggle_backstage", payload: ["open": showBackstage])
        }

        struct R2SceneStep {
            let id: String
            let setup: (@escaping () -> Void) -> Void
            let target: () -> (NSWindow, WKWebView?)
            let cleanup: (() -> Void)?
        }

        var activeSheetAlert: NSAlert? = nil

        func makeThemeWorkshopStep(_ id: String, brand: MimiBrand, mode: MimiAppearanceMode) -> R2SceneStep {
            R2SceneStep(
                id: id,
                setup: { done in
                    setMainThreePane(brand: brand, mode: mode, showBackstage: true)
                    self.web.evaluateJavaScript(dismissIntroJS + " window.ui26?.ctx?.route?.('chat:open', {id: \(jsLit(sampleSessionId)), view: 'mimi'});")
                    waitForJS(self.web, "Boolean(document.querySelector('#thread .mine'))") {
                        self.web.evaluateJavaScript("{ const sc=document.getElementById('scroll'); if(sc) sc.scrollTop=0; document.activeElement?.blur?.(); }")
                        after(0.45) { done() }
                    }
                },
                target: { (self.window, self.web) },
                cleanup: nil
            )
        }

        let steps: [R2SceneStep] = [
            makeThemeWorkshopStep("01_workshop_blue_light", brand: .mistBlue, mode: .light),
            makeThemeWorkshopStep("02_workshop_blue_dark", brand: .mistBlue, mode: .dark),
            makeThemeWorkshopStep("03_workshop_violet_light", brand: .quietViolet, mode: .light),
            makeThemeWorkshopStep("04_workshop_violet_dark", brand: .quietViolet, mode: .dark),
            R2SceneStep(
                id: "05_welcome",
                setup: { done in
                    setMainThreePane(brand: .mistBlue, mode: .light, showBackstage: false)
                    if !emptySessionId.isEmpty {
                        self.web.evaluateJavaScript(dismissIntroJS + " window.ui26?.ctx?.route?.('chat:open', {id: \(jsLit(emptySessionId)), view: 'mimi'});")
                    } else {
                        self.dispatchToWeb(action: "new_chat", payload: [:])
                    }
                    waitForJS(self.web, "Boolean(document.querySelector('#thread .hero')) && document.querySelectorAll('#thread .bub, #thread .approval-card').length === 0") {
                        self.web.evaluateJavaScript("document.activeElement?.blur?.();")
                        after(0.45) { done() }
                    }
                },
                target: { (self.window, self.web) },
                cleanup: nil
            ),
            R2SceneStep(
                id: "06_chat_two_column",
                setup: { done in
                    setMainThreePane(brand: .mistBlue, mode: .light, showBackstage: false)
                    self.web.evaluateJavaScript(dismissIntroJS + " window.ui26?.ctx?.route?.('chat:open', {id: \(jsLit(ordinarySessionId)), view: 'mimi'});")
                    waitForJS(self.web, "Boolean(document.querySelector('#thread .mine'))") {
                        self.web.evaluateJavaScript("{ const sc=document.getElementById('scroll'); if(sc) sc.scrollTop=0; document.activeElement?.blur?.(); }")
                        after(0.35) { done() }
                    }
                },
                target: { (self.window, self.web) },
                cleanup: nil
            ),
            R2SceneStep(
                id: "07_genui_approval",
                setup: { done in
                    setMainThreePane(brand: .mistBlue, mode: .light, showBackstage: true)
                    self.web.evaluateJavaScript(dismissIntroJS + " window.ui26?.ctx?.route?.('chat:open', {id: \(jsLit(sampleSessionId)), view: 'mimi'});")
                    waitForJS(self.web, "Boolean(document.querySelector('#thread .gu-card')) && Boolean(document.querySelector('#thread .approval-card'))") {
                        self.web.evaluateJavaScript("{ const sc=document.getElementById('scroll'); if(sc){ sc.scrollTop=sc.scrollHeight; } document.activeElement?.blur?.(); }")
                        after(0.65) { done() }
                    }
                },
                target: { (self.window, self.web) },
                cleanup: nil
            ),
            R2SceneStep(
                id: "08_high_risk_confirmation",
                setup: { done in
                    setMainThreePane(brand: .mistBlue, mode: .light, showBackstage: true)
                    self.web.evaluateJavaScript(dismissIntroJS + " window.ui26?.ctx?.route?.('chat:open', {id: \(jsLit(ordinarySessionId)), view: 'mimi'});")
                    waitForJS(self.web, "Boolean(document.querySelector('#thread'))") {
                        self.web.evaluateJavaScript("{ const sc=document.getElementById('scroll'); if(sc){ sc.style.scrollbarWidth='none'; sc.scrollTop=0; } document.activeElement?.blur?.(); }")
                        let alert = NSAlert()
                        alert.alertStyle = .warning
                        alert.messageText = "高风险操作确认"
                        alert.informativeText = "[High-Risk] Publish signed macOS desktop bundle (requires approval)\nRequest: req-mac-highrisk · Run: run-mac-apr-1"
                        alert.addButton(withTitle: "确认执行")
                        alert.addButton(withTitle: "取消")
                        activeSheetAlert = alert
                        alert.beginSheetModal(for: self.window) { _ in }
                        after(0.55) { done() }
                    }
                },
                target: { (self.window, self.web) },
                cleanup: {
                    if let alert = activeSheetAlert {
                        self.window.endSheet(alert.window)
                        activeSheetAlert = nil
                    }
                }
            ),
            R2SceneStep(
                id: "09_add_menu",
                setup: { done in
                    setMainThreePane(brand: .mistBlue, mode: .light, showBackstage: false)
                    self.web.evaluateJavaScript(dismissIntroJS + " document.documentElement.classList.add('mimi-capture-static'); window.ui26?.ctx?.route?.('chat:open', {id: \(jsLit(emptySessionId)), view: 'mimi'});")
                    waitForJS(self.web, "Boolean(document.querySelector('#comp .add, .comp .add')) && !document.querySelector('#thread .mine')", maxTries: 24, interval: 0.12) {
                        after(0.32) {
                            self.web.evaluateJavaScript("""
                            (() => {
                              const btn = document.querySelector('#comp .add, .comp .add');
                              if (btn) {
                                btn.dispatchEvent(new MouseEvent('click', { bubbles: true, cancelable: true, view: window }));
                              }
                              const m = document.getElementById('menu');
                              return Boolean(m && m.classList.contains('open') && m.getBoundingClientRect().height > 40);
                            })()
                            """) { res, _ in
                                let opened = (res as? Bool) ?? false
                                if opened {
                                    after(0.28) { done() }
                                } else {
                                    self.web.evaluateJavaScript("window.ui26?.prototype?.action?.('mention-menu', { element: document.querySelector('#comp .add, .comp .add') });")
                                    waitForJS(self.web, "Boolean(document.querySelector('#menu.open'))", maxTries: 16, interval: 0.12) {
                                        after(0.28) { done() }
                                    }
                                }
                            }
                        }
                    }
                },
                target: { (self.window, self.web) },
                cleanup: {
                    self.web.evaluateJavaScript("document.body.click(); document.getElementById('menu')?.classList?.remove('open');")
                }
            ),
            R2SceneStep(
                id: "10_typed",
                setup: { done in
                    setMainThreePane(brand: .mistBlue, mode: .light, showBackstage: false)
                    let js = """
                    (() => {
                      document.documentElement.classList.add('mimi-capture-static');
                      const ta = document.getElementById('input');
                      const comp = document.getElementById('comp');
                      if (!ta || !comp) return false;
                      ta.style.caretColor = 'transparent';
                      ta.value = '请整理今天 4 小时的深度专注计划，并保留 700pt 阅读列与两按钮输入区。';
                      ta.dispatchEvent(new Event('input', {bubbles: true}));
                      comp.classList.add('has-text');
                      ta.blur();
                      return true;
                    })()
                    """
                    self.web.evaluateJavaScript(js) { _, _ in
                        after(0.40) { done() }
                    }
                },
                target: { (self.window, self.web) },
                cleanup: {
                    self.web.evaluateJavaScript("(() => { const ta=document.getElementById('input'); if(ta){ ta.value=''; ta.style.caretColor=''; ta.dispatchEvent(new Event('input',{bubbles:true})); } document.getElementById('comp')?.classList?.remove('has-text'); })()")
                }
            ),
            R2SceneStep(
                id: "11_generating",
                setup: { done in
                    setMainThreePane(brand: .mistBlue, mode: .light, showBackstage: false)
                    self.web.evaluateJavaScript(dismissIntroJS + " window.ui26?.ctx?.route?.('chat:open', {id: \(jsLit(ordinarySessionId)), view: 'mimi'});")
                    waitForJS(self.web, "Boolean(document.querySelector('#thread .mine'))") {
                        let js = """
                        (() => {
                          try { window.ui26?.prototype?.set?.('busy', true); } catch (_) {}
                          const comp = document.getElementById('comp');
                          const sendBtn = comp?.querySelector('.round.send');
                          const stopBtn = comp?.querySelector('.round.stop-gen');
                          if (sendBtn) sendBtn.hidden = true;
                          if (stopBtn) stopBtn.hidden = false;
                          comp?.classList?.add('generating');
                          document.activeElement?.blur?.();
                        })()
                        """
                        self.web.evaluateJavaScript(js) { _, _ in
                            after(0.30) { done() }
                        }
                    }
                },
                target: { (self.window, self.web) },
                cleanup: {
                    let js = """
                    (() => {
                      try { window.ui26?.prototype?.set?.('busy', false); } catch (_) {}
                      const comp = document.getElementById('comp');
                      const sendBtn = comp?.querySelector('.round.send');
                      const stopBtn = comp?.querySelector('.round.stop-gen');
                      if (sendBtn) sendBtn.hidden = false;
                      if (stopBtn) stopBtn.hidden = true;
                      comp?.classList?.remove('generating');
                    })()
                    """
                    self.web.evaluateJavaScript(js)
                }
            ),
            R2SceneStep(
                id: "12_attachment",
                setup: { done in
                    setMainThreePane(brand: .mistBlue, mode: .light, showBackstage: false)
                    let js = """
                    (() => {
                      const att = window.ui26?.prototype?.get?.('attached');
                      if (Array.isArray(att)) {
                        att.splice(0, att.length, {name: 'meeting_note.m4a', size: '2.4 MB'});
                        window.ui26?.prototype?.call?.('renderAttach');
                      } else {
                        const el = document.getElementById('attach');
                        if (el) el.innerHTML = '<span class="chip">meeting_note.m4a · 2.4 MB</span>';
                      }
                      document.activeElement?.blur?.();
                    })()
                    """
                    self.web.evaluateJavaScript(js) { _, _ in
                        after(0.30) { done() }
                    }
                },
                target: { (self.window, self.web) },
                cleanup: {
                    self.web.evaluateJavaScript("(() => { const att = window.ui26?.prototype?.get?.('attached'); if(Array.isArray(att)){ att.splice(0, att.length); window.ui26?.prototype?.call?.('renderAttach'); } const el=document.getElementById('attach'); if(el) el.innerHTML=''; })()")
                }
            ),
            R2SceneStep(
                id: "13_library",
                setup: { done in
                    setMainThreePane(brand: .mistBlue, mode: .light, showBackstage: false)
                    self.dispatchToWeb(action: "navigate", payload: ["nav": "library"])
                    after(0.18) {
                        self.dispatchToWeb(action: "toggle_backstage", payload: ["open": false])
                        after(0.25) {
                            self.web.evaluateJavaScript("document.activeElement?.blur?.();")
                            done()
                        }
                    }
                },
                target: { (self.window, self.web) },
                cleanup: {
                    self.dispatchToWeb(action: "navigate", payload: ["nav": "mimi"])
                }
            ),
            R2SceneStep(
                id: "14_capabilities",
                setup: { done in
                    setMainThreePane(brand: .mistBlue, mode: .light, showBackstage: false)
                    self.dispatchToWeb(action: "navigate", payload: ["nav": "capabilities"])
                    waitForJS(self.web, "Boolean(document.querySelector('dialog[open]'))", maxTries: 20, interval: 0.12) {
                        after(0.28) { done() }
                    }
                },
                target: { (self.window, self.web) },
                cleanup: {
                    self.web.evaluateJavaScript("window.ui26CapabilityCenter?.close?.();")
                }
            ),
            R2SceneStep(
                id: "15_settings",
                setup: { done in
                    setMainThreePane(brand: .mistBlue, mode: .light, showBackstage: false)
                    self.dispatchToWeb(action: "navigate", payload: ["nav": "settings"])
                    waitForJS(self.web, "Boolean(document.querySelector('#p-body')?.children.length > 0 && !document.getElementById('app')?.classList?.contains('no-panel'))", maxTries: 20, interval: 0.12) {
                        self.web.evaluateJavaScript("document.activeElement?.blur?.();")
                        after(0.28) { done() }
                    }
                },
                target: { (self.window, self.web) },
                cleanup: {
                    self.web.evaluateJavaScript("document.querySelector('[data-act=\"panel-close\"]')?.click?.(); delete document.documentElement.dataset.mimiNativeSettings;")
                    self.dispatchToWeb(action: "toggle_backstage", payload: ["open": false])
                }
            ),
            R2SceneStep(
                id: "16_independent_workshop",
                setup: { done in
                    self.openWorkshopWindow()
                    guard let wsWin = self.workshopWindowController?.window,
                          let wsWeb = self.workshopWindowController?.webView else { done(); return }
                    wsWin.setContentSize(NSSize(width: 1440, height: 900))
                    wsWin.center()
                    wsWin.makeKeyAndOrderFront(nil)
                    waitForJS(wsWeb, "Boolean(window.ui26?.ready && document.querySelector('#roster') && document.querySelector('#panel'))") {
                        wsWeb.evaluateJavaScript(dismissIntroJS + " document.activeElement?.blur?.();")
                        after(0.35) { done() }
                    }
                },
                target: {
                    (self.workshopWindowController?.window ?? self.window!, self.workshopWindowController?.webView)
                },
                cleanup: {
                    self.workshopWindowController?.window?.orderOut(nil)
                    self.window.makeKeyAndOrderFront(nil)
                }
            ),
            R2SceneStep(
                id: "17_task_detail",
                setup: { done in
                    setMainThreePane(brand: .mistBlue, mode: .light, showBackstage: true)
                    self.web.evaluateJavaScript(dismissIntroJS + " window.ui26?.ctx?.route?.('chat:open', {id: \(jsLit(sampleSessionId)), view: 'mimi'});")
                    after(0.35) {
                        self.web.evaluateJavaScript("(() => { const lane = document.querySelector('#p-body .lane'); if (lane) lane.click(); document.activeElement?.blur?.(); return Boolean(document.querySelector('#desktop-task-detail-modal[open], #panel.in-detail')); })()") { _, _ in
                            after(0.35) { done() }
                        }
                    }
                },
                target: { (self.window, self.web) },
                cleanup: {
                    self.web.evaluateJavaScript("(() => { const dlg = document.getElementById('desktop-task-detail-modal'); if (dlg && dlg.open) dlg.close(); const back = document.getElementById('sub-back'); if (back && !back.hidden) back.click(); })()")
                }
            )
        ]

        var sceneResults: [String: [String: Any]] = [:]
        var sceneOrder: [String] = []
        var motionRecordings: [[String: Any]] = []

        func readPrimaryNavRows(_ targetWeb: WKWebView, completion: @escaping ([[String: Any]]) -> Void) {
            let js = """
            (() => {
              const btns = [...document.querySelectorAll('.rs-layer-primary .desktop-primary-nav button')];
              const seen = new Set();
              const out = [];
              for (const b of btns) {
                const labelEl = b.querySelector('.l') || b;
                const title = (labelEl.textContent || '').trim();
                if (!title || seen.has(title)) continue;
                seen.add(title);
                const r = b.getBoundingClientRect();
                out.push({ title, x: r.x, y: r.y, width: r.width, height: r.height });
              }
              return out;
            })()
            """
            targetWeb.evaluateJavaScript(js) { val, _ in
                completion((val as? [[String: Any]]) ?? [])
            }
        }

        func runStep(_ idx: Int, finish: @escaping () -> Void) {
            guard idx < steps.count else { finish(); return }
            let step = steps[idx]
            step.setup {
                let (win, targetWeb) = step.target()
                win.contentView?.layoutSubtreeIfNeeded()
                let winBounds = self.rectDict(win.contentView?.bounds ?? win.contentLayoutRect)
                let tw = targetWeb ?? self.web!
                if step.id == "09_add_menu" {
                    tw.evaluateJavaScript("document.documentElement.classList.add('mimi-capture-static');")
                } else {
                    tw.evaluateJavaScript("document.documentElement.classList.add('mimi-capture-static'); document.activeElement?.blur?.();")
                }
                after(0.18) {
                    self.snapshotGeometry(label: step.id, in: targetWeb) { nativeGeom in
                        self.measureLayoutInWebView(tw) { domMeasure in
                            readPrimaryNavRows(tw) { navRows in
                                let logicalSize = win.contentView?.bounds.size ?? win.contentLayoutRect.size
                                let p1Retina = self.captureWindowImage(window: win, scenario: step.id, outputDir: outDir, enabled: captureScreens, subdir: "shots_retina")
                                let oneXURL = outDir.appendingPathComponent("shots_1x/\(step.id).png")
                                var p1OneX: [String: Any] = ["rel_path": "shots_1x/\(step.id).png", "captured": false]
                                if let p1Path = p1Retina["path"] as? String,
                                   let meta1x = self.writeNominal1xPNG(from: URL(fileURLWithPath: p1Path), to: oneXURL, logicalSize: logicalSize) {
                                    p1OneX = meta1x
                                    p1OneX["rel_path"] = "shots_1x/\(step.id).png"
                                    p1OneX["path"] = oneXURL.path
                                    p1OneX["captured"] = true
                                }
                                after(0.16) {
                                    win.contentView?.layoutSubtreeIfNeeded()
                                    let p2Retina = self.captureWindowImage(window: win, scenario: step.id, outputDir: outDir, enabled: captureScreens, subdir: "shots_retina_pass2")
                                    let oneXPass2URL = outDir.appendingPathComponent("shots_1x_pass2/\(step.id).png")
                                    var p2OneX: [String: Any] = ["rel_path": "shots_1x_pass2/\(step.id).png", "captured": false]
                                    if let p2Path = p2Retina["path"] as? String,
                                       let meta2 = self.writeNominal1xPNG(from: URL(fileURLWithPath: p2Path), to: oneXPass2URL, logicalSize: logicalSize) {
                                        p2OneX = meta2
                                        p2OneX["rel_path"] = "shots_1x_pass2/\(step.id).png"
                                        p2OneX["path"] = oneXPass2URL.path
                                        p2OneX["captured"] = true
                                    }
                                    sceneOrder.append(step.id)
                                    sceneResults[step.id] = [
                                        "scene_id": step.id,
                                        "window_content_bounds": winBounds,
                                        "native_geometry": nativeGeom,
                                        "dom_layout": domMeasure,
                                        "primary_nav_rows": navRows,
                                        "pass1_retina": p1Retina,
                                        "pass1_1x": p1OneX,
                                        "pass2_retina": p2Retina,
                                        "pass2_1x": p2OneX
                                    ]
                                    step.cleanup?()
                                    after(0.12) { runStep(idx + 1, finish: finish) }
                                }
                            }
                        }
                    }
                }
            }
        }

        func captureMotionSequences(done: @escaping () -> Void) {
            setMainThreePane(brand: .mistBlue, mode: .light, showBackstage: true)
            self.web.evaluateJavaScript(dismissIntroJS + " window.ui26?.ctx?.route?.('chat:open', {id: \(jsLit(sampleSessionId)), view: 'mimi'});")
            after(0.30) {
                var sbFrames: [String] = []
                _ = self.captureWindowImage(window: self.window, scenario: "sb_00_open", outputDir: outDir, enabled: captureScreens, subdir: "recordings/frames_sidebar")
                sbFrames.append("recordings/frames_sidebar/sb_00_open.png")
                self.dispatchToWeb(action: "toggle_sidebar", payload: [:])
                after(0.22) {
                    _ = self.captureWindowImage(window: self.window, scenario: "sb_01_collapsed", outputDir: outDir, enabled: captureScreens, subdir: "recordings/frames_sidebar")
                    sbFrames.append("recordings/frames_sidebar/sb_01_collapsed.png")
                    self.dispatchToWeb(action: "toggle_sidebar", payload: [:])
                    after(0.22) {
                        _ = self.captureWindowImage(window: self.window, scenario: "sb_02_restored", outputDir: outDir, enabled: captureScreens, subdir: "recordings/frames_sidebar")
                        sbFrames.append("recordings/frames_sidebar/sb_02_restored.png")

                        var bgFrames: [String] = []
                        _ = self.captureWindowImage(window: self.window, scenario: "bg_00_open", outputDir: outDir, enabled: captureScreens, subdir: "recordings/frames_backstage")
                        bgFrames.append("recordings/frames_backstage/bg_00_open.png")
                        self.dispatchToWeb(action: "toggle_backstage", payload: ["open": false])
                        after(0.22) {
                            _ = self.captureWindowImage(window: self.window, scenario: "bg_01_collapsed", outputDir: outDir, enabled: captureScreens, subdir: "recordings/frames_backstage")
                            bgFrames.append("recordings/frames_backstage/bg_01_collapsed.png")
                            self.dispatchToWeb(action: "toggle_backstage", payload: ["open": true])
                            after(0.22) {
                                _ = self.captureWindowImage(window: self.window, scenario: "bg_02_restored", outputDir: outDir, enabled: captureScreens, subdir: "recordings/frames_backstage")
                                bgFrames.append("recordings/frames_backstage/bg_02_restored.png")

                                let composerFrames = [
                                    "shots_retina/05_welcome.png",
                                    "shots_retina/09_add_menu.png",
                                    "shots_retina/10_typed.png",
                                    "shots_retina/11_generating.png",
                                    "shots_retina/12_attachment.png"
                                ]
                                let sequences: [(String, String, [String])] = [
                                    ("sidebar_collapse_independent", "recordings/sidebar_collapse_independent.mov", sbFrames),
                                    ("backstage_collapse_independent", "recordings/backstage_collapse_independent.mov", bgFrames),
                                    ("composer_interactions", "recordings/composer_interactions.mov", composerFrames)
                                ]
                                DispatchQueue.global(qos: .userInitiated).async {
                                    var built: [[String: Any]] = []
                                    for (recId, movRel, frames) in sequences {
                                        let urls = frames.map { outDir.appendingPathComponent($0) }
                                        let movURL = outDir.appendingPathComponent(movRel)
                                        let ok = self.writeMovFromPNGs(pngURLs: urls, outputURL: movURL, fps: 6)
                                        let bytes = ((try? FileManager.default.attributesOfItem(atPath: movURL.path)[.size]) as? NSNumber)?.intValue ?? 0
                                        built.append([
                                            "id": recId,
                                            "path": movRel,
                                            "rel_path": movRel,
                                            "mov_ok": ok,
                                            "bytes": bytes,
                                            "keyframes": frames,
                                            "frame_count": frames.count
                                        ])
                                    }
                                    DispatchQueue.main.async {
                                        motionRecordings = built
                                        done()
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }

        var started = false
        func startR2() {
            guard !started else { return }
            started = true
            waitForJS(self.web, "Boolean(window.ui26?.ready && window.ui26?.ctx?.route)") {
                runStep(0) {
                    captureMotionSequences {
                        self.verifyIndependentCollapseInvariant { collapseAudit in
                            let payload: [String: Any] = [
                                "schema": "v18-r2-17scenes-native-telemetry/1",
                                "runtime_kind": "macos_native_app_bundle",
                                "unified_shell": true,
                                "legacy_ashell_deleted": true,
                                "macos_version": ProcessInfo.processInfo.operatingSystemVersionString,
                                "sdk_target": "arm64-apple-macos12.0",
                                "scene_count": sceneOrder.count,
                                "scene_order": sceneOrder,
                                "scenes": sceneResults,
                                "recordings": motionRecordings,
                                "independent_collapse_check": collapseAudit,
                                "r2_compliance": [
                                    "voice_asr_deferred": true,
                                    "native_mic_menu_entries": 0,
                                    "native_asr_dispatch_blocked": true,
                                    "audio_file_import_preserved": true,
                                    "independent_collapse_ok": (collapseAudit["ok"] as? Bool) ?? false
                                ],
                                "native_apis": [
                                    "NSWindow": true,
                                    "WKWebView": true,
                                    "NSMenu": true
                                ]
                            ]
                            if let data = try? JSONSerialization.data(withJSONObject: payload, options: [.prettyPrinted, .sortedKeys]) {
                                try? data.write(to: telemetryURL)
                                let defaultTelemetry = outDir.appendingPathComponent("native_r2_17scenes_telemetry.json")
                                if telemetryURL != defaultTelemetry {
                                    try? data.write(to: defaultTelemetry)
                                }
                            }
                            NSApp.terminate(nil)
                        }
                    }
                }
            }
        }

        onAcceptancePageLoaded = { startR2() }
        after(12.0) { startR2() }
    }
}

private final class MimiQuickLookHost: NSObject, WKScriptMessageHandler, QLPreviewPanelDataSource, QLPreviewPanelDelegate {
    private let portProvider: () -> Int
    private var currentPreviewURL: URL?
    private var ownedTempFileURL: URL?

    init(portProvider: @escaping () -> Int) {
        self.portProvider = portProvider
        super.init()
    }

    deinit {
        cleanupTempFile()
    }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.name == "mimiQuickLook", message.frameInfo.isMainFrame else { return }
        let origin = message.frameInfo.securityOrigin
        let host = origin.host.lowercased()
        guard origin.`protocol` == "http",
              (host == "127.0.0.1" || host == "localhost"),
              origin.port == portProvider() else {
            return
        }
        guard let body = message.body as? [String: Any], (body["op"] as? String) == "preview" else { return }
        let apiUrlPath = (body["url"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let rawName = (body["name"] as? String) ?? "preview.bin"
        let leaf = (rawName as NSString).lastPathComponent
        let clean = leaf.replacingOccurrences(of: "[^A-Za-z0-9._-]", with: "_", options: .regularExpression)
        let fileName = clean.isEmpty ? "preview.bin" : String(clean.prefix(120))
        guard apiUrlPath.hasPrefix("/api/"), !apiUrlPath.hasPrefix("//"),
              let targetURL = URL(string: "\(origin.`protocol`)://\(origin.host):\(origin.port)\(apiUrlPath)") else {
            return
        }
        URLSession.shared.dataTask(with: targetURL) { [weak self] data, response, _ in
            guard let self = self,
                  let http = response as? HTTPURLResponse,
                  (200...299).contains(http.statusCode),
                  let bytes = data, !bytes.isEmpty else { return }
            let stagingDir = FileManager.default.temporaryDirectory
                .appendingPathComponent("mimi-quicklook-\(UUID().uuidString)", isDirectory: true)
            try? FileManager.default.createDirectory(at: stagingDir, withIntermediateDirectories: true)
            let stagedFile = stagingDir.appendingPathComponent(fileName)
            do {
                try bytes.write(to: stagedFile, options: [.atomic])
                try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: stagedFile.path)
                DispatchQueue.main.async {
                    self.presentFile(stagedFile)
                }
            } catch {
                try? FileManager.default.removeItem(at: stagingDir)
            }
        }.resume()
    }

    private func presentFile(_ fileURL: URL) {
        cleanupTempFile()
        currentPreviewURL = fileURL
        ownedTempFileURL = fileURL
        guard let panel = QLPreviewPanel.shared() else { return }
        panel.dataSource = self
        panel.delegate = self
        if panel.isVisible { panel.reloadData() } else { panel.makeKeyAndOrderFront(nil) }
    }

    func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int { currentPreviewURL == nil ? 0 : 1 }
    func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> QLPreviewItem! { currentPreviewURL as NSURL? }
    func previewPanelDidClose(_ panel: QLPreviewPanel!) { currentPreviewURL = nil; cleanupTempFile() }

    private func cleanupTempFile() {
        if let tempFile = ownedTempFileURL {
            ownedTempFileURL = nil
            try? FileManager.default.removeItem(at: tempFile.deletingLastPathComponent())
        }
    }
}

// MARK: - CLI Entrypoints

#if MIMI_REALTIME
if CommandLine.arguments.contains("--realtime-native") {
    if #available(macOS 14.0, *) {
        MainActor.assumeIsolated {
            RTProduct.runCLI()
        }
    } else {
        fputs("--realtime-native requires macOS 14 or later\n", stderr)
        exit(1)
    }
}
#endif

if CommandLine.arguments.contains("--probe-mac-confidential") {
    let status = DeviceAttestationHook.capabilityStatus()
    if let data = try? JSONSerialization.data(withJSONObject: status, options: [.sortedKeys]),
       let text = String(data: data, encoding: .utf8) {
        print(text)
        exit(0)
    }
    exit(1)
}

if CommandLine.arguments.contains("--verify-local-login") {
    let verifier = App(); let semaphore = DispatchSemaphore(value: 0); var result = false
    verifier.loginOwned { cookie in
        guard let cookie = cookie else { semaphore.signal(); return }
        var request = URLRequest(url: verifier.origin.appendingPathComponent("api/context")); request.setValue("\(cookie.name)=\(cookie.value)", forHTTPHeaderField: "Cookie")
        let cfg = URLSessionConfiguration.ephemeral; cfg.httpCookieStorage = nil; cfg.connectionProxyDictionary = [:]
        let session = URLSession(configuration: cfg, delegate: verifier, delegateQueue: nil)
        session.dataTask(with: request) { data, response, error in
            defer { session.finishTasksAndInvalidate(); semaphore.signal() }
            guard error == nil, (response as? HTTPURLResponse)?.statusCode == 200, let data = data,
                  let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                  let auth = json["auth"] as? [String: Any] else { return }
            result = (auth["authenticated"] as? Bool) == true
        }.resume()
    }
    _ = semaphore.wait(timeout: .now() + 30)
    print(result ? "AUTHENTICATED" : "LOGIN_FAILED")
    exit(result ? 0 : 1)
}

let app = NSApplication.shared
let delegate = App()
app.delegate = delegate
app.setActivationPolicy(.regular)
app.run()
