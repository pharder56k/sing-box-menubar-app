# pharder56k/homebrew-tap

Homebrew tap for [SingBoxMenuBar](https://github.com/pharder56k/sing-box-menubar-app) —
a lightweight native macOS menu-bar remote for sing-box 1.14+.

```bash
brew tap pharder56k/tap
brew install --cask sing-box-menubar
```

## For maintainers

This repository only hosts the cask definition (`Casks/sing-box-menubar.rb`).
On each app release:

1. In the app repo, run `scripts/render-homebrew-cask.sh <version> <dmg-path>`
   (or pass the DMG sha256 directly) to refresh `version` / `sha256` / `url`.
2. Copy the rendered cask here, commit, and push.
3. Verify locally with `brew install --cask ./Casks/sing-box-menubar.rb`
   or `ruby -c Casks/sing-box-menubar.rb`.

Note: SingBoxMenuBar is ad-hoc signed and not notarized; users who hit a
Gatekeeper warning on first launch should run
`xattr -dr com.apple.quarantine /Applications/SingBoxMenuBar.app`
(the cask's `caveats` also print this). See the app repo's README.
