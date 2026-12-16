# Google sign-in for Daybreak

Configured builds offer **Sign In with Google** under **Settings → Connections → Gmail**. To use a different OAuth project, select the custom client option. An unconfigured build supports **Import Desktop Client** directly.

## Google Drive, Docs and Sheets

Drive uses a separate desktop sign-in and Keychain entry. To use your own project, follow the desktop client and test audience steps below. Enable the [Drive API](https://console.cloud.google.com/apis/library/drive.googleapis.com), [Docs API](https://console.cloud.google.com/apis/library/docs.googleapis.com) and [Sheets API](https://console.cloud.google.com/apis/library/sheets.googleapis.com). Drive alone needs no Gmail, People or Gemini permissions.

Under **Google Auth Platform → Data Access**, configure the [Drive scopes](https://developers.google.com/workspace/drive/api/guides/api-specific-auth) used by the modes you offer.

| OAuth scope | Use in Daybreak |
| --- | --- |
| `https://www.googleapis.com/auth/drive.readonly` | Required in the default mode to find and preview existing files and read comments. Covers all accessible Drive files. |
| `https://www.googleapis.com/auth/drive.file` | Requested alongside read access. Allows creating Docs and Sheets and commenting on files authorized for this app. Decline it for read-only use. |
| `https://www.googleapis.com/auth/drive` | Requested on its own only when **Allow replies on existing Drive files** is on. This grants full Drive access, including edits and deletions. Daybreak uses the extra access for [comment replies](https://developers.google.com/workspace/drive/api/reference/rest/v3/replies/create). |

In **Settings → Connections → Google Drive**, use **Import Desktop Client…** or the configured client and sign in. Test read-only access, file creation and replies separately with disposable test files. Check [Google’s review requirements](https://developers.google.com/workspace/drive/api/guides/api-specific-auth) for the restricted read and full Drive scopes before public distribution.

## Gemini Decision 2

New inboxes start with **Settings → Triage → Gemini Decision 2 → Google sign-in** selected and all sources off. Gemini sign-in is independent of Gmail. The [Google Cloud Decisions API](https://docs.cloud.google.com/gemini/platform/models/capabilities/decisions/developer-guide) uses a billed Cloud project. A Gemini app subscription alone does not provide this access.

1. Choose a [Cloud project](https://console.cloud.google.com/projectselector2/home/dashboard) with billing enabled. Enable the [Gemini platform API](https://console.cloud.google.com/apis/library/aiplatform.googleapis.com). Your account needs `aiplatform.endpoints.predict` and `serviceusage.services.use` on that project. Google’s guide lists the Agent Platform User and Service Usage Consumer roles.
2. Use a configured desktop client or create one in [Google Auth Platform](https://console.cloud.google.com/auth/overview). Configure the audience, add your account as a test user if needed, and add `https://www.googleapis.com/auth/cloud-platform` under **Data Access**. This scope authorizes broad Cloud access within your account’s permissions. Use an account with limited permissions. Daybreak uses this grant only for Gemini triage. No Gmail or Contacts scopes are needed.
3. For a custom client, create a **Desktop app** under [Clients](https://console.cloud.google.com/auth/clients). Download the JSON and choose **Import Desktop Client…** or **Change Client…** in Triage. Keep the download private. Check the **Cloud project ID** that will receive the charges. It can differ from the OAuth client’s project.
4. Click **Sign In with Google**. After browser consent, Daybreak tests the project with a fictional approval request. Only a successful result saves the grant to Keychain. Then enable individual sources. Existing Gmail requires a separate confirmation.

If a grant expires or is revoked, choose **Change…** and sign in again. **Disconnect…** removes the local Gemini grant and turns off all sources. To revoke access at Google, review [Google Account connections](https://myaccount.google.com/connections). Revoking a shared OAuth app there may affect other grants for that app.

## Create a Gmail test client

1. Select a dedicated [Google Cloud project](https://console.cloud.google.com/projectselector2/home/dashboard). Enable the [Gmail API](https://console.cloud.google.com/apis/library/gmail.googleapis.com) in the project that owns the desktop client. Enable the [People API](https://console.cloud.google.com/apis/library/people.googleapis.com) for profile photos and contacts.
2. In [Google Auth Platform](https://console.cloud.google.com/auth/overview), configure the app name, support email, audience and developer email. Review the [Google API Services User Data Policy](https://developers.google.com/terms/api-services-user-data-policy). For external testing, keep the audience in **Testing** and add each approved tester in [Audience](https://console.cloud.google.com/auth/audience).
3. Configure the following scopes under [Data Access](https://console.cloud.google.com/auth/scopes). Use the exact values requested by [GoogleAccess](../Sources/DaybreakCore/Google.swift).
4. In [Clients](https://console.cloud.google.com/auth/clients), create a **Desktop app** client. Download its JSON into a private location outside the checkout. Import it in Daybreak. A web client or service account cannot be substituted.
5. Test granting and declining Contacts during Google consent. Verify that cancelling consent leaves prior credentials intact. Use a controlled mailbox to verify a send and a reversible Gmail read-status change before a pilot. For first sign-in, leave Gmail triage and automatic drafting off.

| OAuth scope | Use in Daybreak |
| --- | --- |
| `https://www.googleapis.com/auth/gmail.modify` | Read Inbox and Sent, refresh threads, download attachments, check the primary [sending address and name](https://developers.google.com/workspace/gmail/api/reference/rest/v1/users.settings.sendAs/list), send messages after the Undo countdown, and explicitly mark Gmail threads read or unread. |
| `https://www.googleapis.com/auth/userinfo.profile` | Read the account holder’s name and profile photo from the People API. |
| `https://www.googleapis.com/auth/contacts.readonly` | Requested by default. Read saved contacts’ names, addresses and photos for exact matches and recipient suggestions. |
| `https://www.googleapis.com/auth/contacts.other.readonly` | Read email addresses and profile photos from [Other contacts](https://developers.google.com/people/api/rest/v1/otherContacts/list) for photo matching only. |

Signing in uses the [installed-app browser flow](https://developers.google.com/identity/protocols/oauth2/native-app) with an ephemeral IPv4 loopback port, PKCE and a fresh state value. Daybreak keeps grants in macOS Keychain. Users can decline either Contacts permission and still use Gmail. Existing accounts need to reconnect for Other contacts. To revoke the grant itself, use [Google Account connections](https://myaccount.google.com/connections).

Google can approve sign-in even when the Gmail API is disabled. Daybreak checks your Gmail profile before saving the connection. If that check reports a disabled API, choose **Open Gmail API in Google Cloud**. Check that the selected project matches the `project_id` in the desktop client JSON, enable the API, then wait a few minutes and sign in again with the same client.

## Packaging

For a local installation you can place the downloaded JSON at `~/Library/Application Support/Daybreak/GoogleDesktopClient.json` (use the `Daybreak Preview` directory for Preview). Restrict the file to your user. A bundled configuration takes precedence. Never commit the download or store a user token in it.

To build an app with a configured desktop client, run this in the checkout before signing.

```sh
DAYBREAK_GOOGLE_CLIENT="$HOME/private/desktop-client.json" ./scripts/build-app.sh release
```

The packaging script copies only the installed client ID and client secret fields. Anyone with the binary can recover these desktop client values. Never include a confidential web client, service account, access token or refresh token. The signing build needs its own configuration. A file on one developer’s Mac does not configure CI.

## Public distribution

Google lists Gmail modify as a [restricted scope](https://developers.google.com/workspace/gmail/api/auth/scopes). Before public distribution, review the [verification and assessment requirements](https://developers.google.com/identity/protocols/oauth2/production-readiness/restricted-scope-verification) for the actual deployment, including optional submission of email to cloud-backed models. Prepare a verified website, accurate privacy disclosures, scope justifications, a consent walkthrough and a deletion procedure. Complete the applicable review before advertising public Google sign-in. Keep the testing client separate from production.

See [local storage](../SECURITY.md), [message processing](TRIAGE.md) and the [pilot checklist](PILOT.md).
