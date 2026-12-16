# Install and Relaunch trusts an Ed25519 signature made outside CI, and nothing else

**Install and Relaunch** replaces the running app with the one in a release's disk image only when a **Release Signature** checks out: an Ed25519 signature over the disk image's bytes, in a `.sig` file beside it, made with a private key that is kept out of the repository and out of CI. The matching public key is one line of the app's source (`UpdateTrust.publicKeyBase64` in `Sources/UsageCore/Application/Updates/UpdatePackage.swift`), and `scripts/release-sign.swift` reads that same line, so the key a release is signed with and the key the app checks cannot drift apart. A release without a `.sig`, or with anything else the rules do not expect, still shows in the panel, with a **Download** button that opens the release page instead of an install button.

## Why a signature of our own

The app is ad-hoc signed and not notarized: macOS vouches for nothing about where a copy came from. Everything else the install can look at comes from the same place as the disk image itself.

- **GitHub's sha256 digest only catches damage.** It is listed in the same release reply that names the file. Whoever can replace the file (a leaked token, a changed workflow) gets a new digest listed with it. The app checks it, so a cut or corrupted download stops before anything is mounted, but it proves nothing about who made the file.
- **`codesign --verify --deep --strict` only checks integrity.** An ad-hoc signature carries no identity; anyone can make one. It shows that the bundle was not changed after it was signed, so a half-copied or tampered bundle is refused, but a whole bundle someone else built and signed passes.
- **The signing key never meets CI, and signs only bytes built beside it.** `scripts/release.sh` builds the disk image on the Mac that holds the private key, signs it there in the same run, and only then publishes both. CI builds no disk image; it only runs the tests on a tag. A forged release needs that private key as well as write access to the releases.
- **A downloaded disk image is never signed.** A signature vouches for the exact bytes it covers. Bytes downloaded from a release or built by CI are whatever whoever can write the releases or change the workflow left there, so signing them would turn a swap into a signed release, and the key would stop nothing. The release script also refuses to build unless the work tree is clean and HEAD is the tag's commit here and on GitHub, so the signed bytes come from the tagged source.

## What else stops a wrong install

- The release files must be named after the release's tag, listed exactly once each with a sha256 digest and a size under the cap, and served from this repository's `releases/download/<tag>/` path on `github.com` over https. Downloads follow redirects only to GitHub's release hosts.
- The app inside the image must have this app's bundle ID and a version equal to the tag and higher than the running one, so a signed older release cannot be installed over a newer one.
- The image is mounted read-only and hidden, and the app is copied out before the image is detached, so what was checked is what gets installed.

## Risks we accept

- **macOS may ask for permissions again.** An ad-hoc copy has a new code signature, and macOS may treat it as a new app for permissions it gave the old one. This has not been confirmed either way.
- **A lost private key stops Install and Relaunch.** Every later release then falls back to **Download** until a version with a new public key is installed by hand. A leaked key needs the same: a release with a new public key, installed by hand.

## Considered options

- **Trust the digest alone.** Simplest, but it comes from the same reply as the file, so it trusts whoever can change the release.
- **Developer ID signing and notarization.** macOS would vouch for the copy, but it needs a paid developer account, which this project does not have.
- **Sign in CI with the key as a secret.** No manual step per release, but a change to the workflow or a leaked CI secret could then sign anything.
- **Let CI build the disk image and sign the downloaded file.** Keeps the key out of CI, but nothing ties the signed bytes to the source: a changed workflow or a replaced release file gets signed as if it were genuine.
- **An update framework such as Sparkle.** It signs updates the same way, but it is a new dependency and brings its own feed file to host.
- **Install without asking.** Never: a restart cuts an account sign-in, a removal or a refresh in progress, so the install starts only when the user presses the button, and not while a sign-in or removal runs.
