# SPDX-License-Identifier: LicenseRef-MITNC-1.1

cask "kith" do
  version "1.0.0"
  sha256 :no_check

  url "https://github.com/Geng-zy/Kith-server/releases/download/v#{version}/Kith-#{version}-arm64.dmg"
  name "Kith"
  desc "Native Apple Silicon macOS AI companion with local MLX voice and timeline memory"
  homepage "https://github.com/Geng-zy/Kith-server"

  depends_on macos: ">= :sequoia"
  depends_on arch: :arm64

  app "Kith.app"

  uninstall quit: "com.kith.desktop"

  zap trash: [
    "~/Library/Application Support/Kith",
    "~/Library/Caches/com.kith.desktop",
    "~/Library/Preferences/com.kith.desktop.plist",
    "~/Library/Saved Application State/com.kith.desktop.savedState",
  ]

  caveats <<~EOS
    Kith is currently distributed without Apple Developer notarization.
    On first launch:
      1. Right-click Kith.app in /Applications and choose "Open", or
      2. Open System Settings -> Privacy & Security and click "Open Anyway", or
      3. Run: xattr -dr com.apple.quarantine /Applications/Kith.app
  EOS
end
