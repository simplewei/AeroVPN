# Encrypted Google Drive sync

[简体中文](GOOGLE.zh-CN.md) · [Back to AeroVPN](README.md)

Sync is optional. The native app requests only OpenID and `https://www.googleapis.com/auth/drive.appdata`. It cannot browse ordinary Drive files. The setup uses the standard Drive API quota and requires no Cloud billing account.

## Set up your project

1. Select your project in [Google Cloud](https://console.cloud.google.com/), enable the [Drive API](https://console.cloud.google.com/apis/library/drive.googleapis.com), and configure branding and audience in [Google Auth Platform](https://console.cloud.google.com/auth/overview). Add your account under test users if you choose external testing.
2. Create a desktop OAuth client and download its JSON. Run `perl SetupGoogle.command` from the repository and drag the file into the prompt. The installer stores it in `~/Library/Application Support/AeroVPN/google.json`. Do not publish this file.
3. Open the app's Google sync panel and choose **Sign in & sync**. Verify the project and account in your browser. If the app folder is empty, choose **Back up** to create the initial backup. The app downloads and verifies new uploads.
4. Use **Show recovery key** in private. Store the Base64-encoded 256-bit key in a password manager, then hide it. Losing both the Keychain item and the recovery key makes backups unrecoverable.

## Restore and sync

On another Mac, install Hiddify Core and AeroVPN and configure the desktop client from the same Google project. Use the same account, enter the recovery key and select **Restore latest**. Select **Cache** to connect without the original Hiddify file. A Mac with the corresponding Keychain item can leave the recovery field blank.

Sync compares the Hiddify source and latest cloud backup at launch and every five minutes while enabled. Local changes create a new version. Cloud changes update the AeroVPN cache only. Simultaneous changes or an initial mismatch require a manual choice. Disconnect before changing source. Avoid concurrent writes from different devices.

Node addresses, credentials and fallback order are encrypted locally with AES-256-GCM. The cloud and cache store ciphertext and a header containing a key fingerprint. Google sees file size and creation time. The recovery key and refresh token remain in the local Keychain. Rebuilding an ad hoc signed app may require fresh Keychain approval. Background sync pauses when access is blocked. Manual sync can request access separately for the refresh token and backup key.

Signing out removes the local refresh token and stops sync. Old versions and the local cache remain. Revoke access in [Google Account](https://myaccount.google.com/connections). External testing usually imposes a [seven-day refresh token lifetime](https://developers.google.com/identity/protocols/oauth2#expiration). Production tokens can also expire or be revoked. See [app data folders](https://developers.google.com/workspace/drive/api/guides/appdata).
