# Reference copy of the cask that `brew install --cask adonis0123/tap/desk-veil` installs.
# The published one lives in the tap and is rendered from Casks/desk-veil.rb.tmpl at release time with the
# SHA-256 of that release's DeskVeil.dmg. Keep the two files in step.
cask "desk-veil" do
  version "0.1.0"
  sha256 :no_check

  url "https://github.com/Adonis0123/desk-veil/releases/download/v#{version}/DeskVeil.dmg"
  name "DeskVeil"
  desc "Black out every display while the Mac stays unlocked and awake"
  homepage "https://github.com/Adonis0123/desk-veil"

  depends_on macos: :tahoe
  depends_on arch: :arm64

  app "DeskVeil.app"
  binary "#{appdir}/DeskVeil.app/Contents/Helpers/desk-veil"

  uninstall quit: "io.github.adonis0123.deskveil"

  zap trash: [
    "~/Library/Application Support/DeskVeil/config.json",
    "~/Library/Application Support/DeskVeil/control.sock",
    "~/Library/Caches/io.github.adonis0123.deskveil",
    "~/Library/HTTPStorages/io.github.adonis0123.deskveil",
    "~/Library/Preferences/io.github.adonis0123.deskveil.plist",
  ]

  caveats <<~EOS
    DeskVeil is a community build: signed with the project's own certificate, not notarized by Apple.
    If macOS blocks the first launch, open System Settings > Privacy & Security and click "Open Anyway".
    If you trust this copy, you can instead clear the quarantine flag:
      xattr -dr com.apple.quarantine "#{appdir}/DeskVeil.app"

    Veil with Control-Option-L, reveal with Esc. The desk-veil command is linked into your PATH.
  EOS
end
