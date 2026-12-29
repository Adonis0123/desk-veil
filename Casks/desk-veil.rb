# Reference cask rendered from Casks/desk-veil.rb.tmpl during releases.
# Community build caveats follow Apple's official "Open Anyway" guidance (never bypass Gatekeeper with xattr).
cask "desk-veil" do
  version "0.1.5"
  sha256 :no_check

  url "https://github.com/Adonis0123/desk-veil/releases/download/v#{version}/DeskVeil.dmg"
  name "DeskVeil"
  desc "Black out every display while the Mac stays unlocked and awake"
  homepage "https://github.com/Adonis0123/desk-veil"

  livecheck do
    url "https://github.com/Adonis0123/desk-veil/releases/latest/download/appcast.xml"
    strategy :sparkle, &:short_version
  end

  auto_updates true
  depends_on macos: :tahoe
  depends_on arch: :arm64

  app "DeskVeil.app"
  binary "#{appdir}/DeskVeil.app/Contents/Helpers/desk-veil"

  uninstall quit: "io.github.adonis0123.deskveil"

  zap trash: [
    "~/Library/Application Support/DeskVeil/config.json",
    "~/Library/Application Support/DeskVeil/control.sock",
    "~/Library/Application Support/DeskVeil/display-map.json",
    "~/Library/Application Support/DeskVeil/recovery.lock",
    "~/Library/Caches/io.github.adonis0123.deskveil",
    "~/Library/HTTPStorages/io.github.adonis0123.deskveil",
    "~/Library/Preferences/io.github.adonis0123.deskveil.plist",
  ]

  caveats <<~EOS
    DeskVeil is a self-signed community build without Apple notarization.
    On macOS 15+, you need to approve DeskVeil.app once at first launch
    (depending on the macOS version, DeskVeil.dmg may be blocked too):
      1. Click "Done" (do not click "Move to Trash").
      2. Open System Settings > Privacy & Security > Security and click
         "Open Anyway" next to DeskVeil
         (Apple guide: https://support.apple.com/en-us/102445).
      3. Stop immediately if macOS warns that the file is damaged or harmful.

    If downloading the DMG manually, use Safari or Chrome directly rather than
    saving it inside sandboxed Mac App Store Feishu or WeChat (quarantine flag
    0x0004 can cause -10810 or Operation not permitted even after Open Anyway).

    Veil with Control-Option-L, reveal with Esc. The desk-veil CLI is linked into your PATH.
  EOS
end
