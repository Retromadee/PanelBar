cask "panelbar" do
  version "1.0.0"
  sha256 "68313b3b35ea9004df44b8ae8f87eafba3edb9a5324728eaadf8f34719fdd61c"

  url "https://github.com/Retromadee/PanelBar/releases/download/v#{version}/PanelBar-#{version}.dmg"
  name "PanelBar"
  desc "Customizable control panel for the macOS menu bar"
  homepage "https://github.com/Retromadee/PanelBar"

  depends_on macos: ">= :ventura"

  auto_updates true

  app "PanelBar.app"

  uninstall quit: "io.github.retromadee.panelbar"

  zap trash: "~/Library/Preferences/io.github.retromadee.panelbar.plist"

  caveats <<~EOS
    PanelBar is not notarized. If macOS blocks it on first open, go to
    System Settings › Privacy & Security and click "Open Anyway".
  EOS
end
