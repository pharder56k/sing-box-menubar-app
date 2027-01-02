cask "sing-box-menubar" do
  version "0.6.15"
  sha256 "98422250da9a517961617a7c9222b55d5d56b6c49a94e0ccb273898d353aba96"

  url "https://github.com/pharder56k/sing-box-menubar-app/releases/download/v#{version}/SingBoxMenuBar-#{version}.dmg"
  name "SingBoxMenuBar"
  desc "Menu-bar remote for sing-box: status, speeds, TUN/proxy takeover"
  homepage "https://github.com/pharder56k/sing-box-menubar-app"

  livecheck do
    url :homepage
    regex(/^v?(\d+(?:\.\d+)+)$/i)
  end

  auto_updates true
  depends_on arch: :arm64
  depends_on macos: :sonoma

  app "SingBoxMenuBar.app"

  zap trash: [
    "~/Library/Application Support/SingBoxMenuBar",
    "~/Library/Caches/com.harder.sing-box-menubar",
    "~/Library/Preferences/com.harder.sing-box-menubar.plist",
  ]

  caveats do
    <<~EOS
      SingBoxMenuBar is ad-hoc signed and NOT notarized by Apple.
      If macOS says the app is "damaged" or "cannot verify the developer"
      on first launch, clear the quarantine flag and open it again:

        xattr -dr com.apple.quarantine /Applications/SingBoxMenuBar.app

      The app manages a separate sing-box core (1.14+) under
      /Library/Application Support/sing-box-menubar/. On first launch,
      use the in-app one-click setup wizard (one admin authorization)
      to install the SingBoxHelper daemon and the core, then import
      your own sing-box 1.14+ config (loopback API on 127.0.0.1:20124).
    EOS
  end
end
