cask "loadvian" do
  version "1.3.0"
  sha256 "4478e91a8aae84140a2860916df74579ba7341efa248d19f7e8d4b082eb15b6b"

  url "https://github.com/onemsoft/loadvian/releases/download/v#{version}/Loadvian-#{version}.dmg"
  name "Loadvian"
  desc "Resource manager for AI-powered development"
  homepage "https://loadvian.com/"

  livecheck do
    url :url
    strategy :github_latest
  end

  depends_on arch: :arm64
  depends_on macos: :tahoe

  app "Loadvian.app"
  binary "#{appdir}/Loadvian.app/Contents/Helpers/loadvian"

  uninstall quit: "com.onemsoft.labs.loadvian"

  zap trash: [
    "~/Library/Application Support/Loadvian",
    "~/Library/Preferences/com.onemsoft.labs.loadvian.plist",
  ]
end
