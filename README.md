# Shengji iOS Build

Standalone iOS SwiftUI client source and unsigned `.ipa` CI workflow for GitHub Actions.

## Security & Configuration

- **Zero build-time secrets**: No API keys, relay URLs, passcodes, certificates, or Team IDs are embedded in this repository or its CI build artifacts.
- **Runtime configuration**: Enter your self-hosted relay HTTPS URL and passcode inside the app after installation; credentials are stored locally in the iOS Keychain.
- **Unsigned build**: The workflow produces an unsigned `.ipa` (`CODE_SIGNING_ALLOWED=NO`). Sign locally on your own device/tooling before installing.

## Building in GitHub Actions

1. Open the **Actions** tab.
2. Select **iOS Unsigned Build** and click **Run workflow**.
3. Download the `ShengjiVerify-unsigned-ipa` artifact when the job finishes (retained for 14 days).