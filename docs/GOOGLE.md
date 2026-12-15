# Google sign-in for Daybreak

Configured builds offer **Sign In with Google** under **Settings → Connections → Gmail**. To use a different OAuth project, select the custom client option. An unconfigured build supports **Import Desktop Client** directly.

## Create a test client

1. Select a dedicated [Google Cloud project](https://console.cloud.google.com/projectselector2/home/dashboard). Enable the [Gmail API](https://console.cloud.google.com/apis/library/gmail.googleapis.com) and the [People API](https://console.cloud.google.com/apis/library/people.googleapis.com).
2. In [Google Auth Platform](https://console.cloud.google.com/auth/overview), configure the app name, support email, audience and developer email. Review the [Google API Services User Data Policy](https://developers.google.com/terms/api-services-user-data-policy). For external testing, keep the audience in **Testing** and add each approved tester in [Audience](https://console.cloud.google.com/auth/audience).
3. Configure the following scopes under [Data Access](https://console.cloud.google.com/auth/scopes). Use the exact values requested by [GoogleAccess](../Sources/DaybreakCore/Google.swift).
4. In [Clients](https://console.cloud.google.com/auth/clients), create a **Desktop app** client. Download its JSON into a private location outside the checkout. Import it in Daybreak. A web client or service account cannot be substituted.
5. Test granting and declining Contacts during Google consent. Verify that cancelling consent leaves prior credentials intact. Use a controlled mailbox to verify a send and a reversible Gmail read-status change before a pilot. For first sign-in, leave Gmail triage and automatic drafting off.

| OAuth scope | Use in Daybreak |
| --- | --- |
| `https://www.googleapis.com/auth/gmail.modify` | Read Inbox and Sent, refresh threads, download attachments, send messages after the Undo countdown, and explicitly mark Gmail threads read or unread. |
| `https://www.googleapis.com/auth/userinfo.profile` | Read the account holder’s name and profile photo from the People API. |
| `https://www.googleapis.com/auth/contacts.readonly` | Requested by default. Read saved contacts’ names, addresses and photos for exact matches and recipient suggestions. |
| `https://www.googleapis.com/auth/contacts.other.readonly` | Read email addresses and profile photos from [Other contacts](https://developers.google.com/people/api/rest/v1/otherContacts/list) for photo matching only. |

Signing in uses the [installed-app browser flow](https://developers.google.com/identity/protocols/oauth2/native-app) with an ephemeral IPv4 loopback port, PKCE and a fresh state value. Daybreak keeps grants in macOS Keychain. Users can decline either Contacts permission and still use Gmail. Existing accounts need to reconnect for Other contacts. To revoke the grant itself, use [Google Account connections](https://myaccount.google.com/connections).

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
