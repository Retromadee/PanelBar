cask "panelbar" do
  version "1.0.1"
  sha256 "f873d938870d08a932bea061b7e1227da75f4b0a3af6abe0350847fd41ea5477"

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
