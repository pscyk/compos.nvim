# Calendar sources for Meetings

Open `:ComposMeetings`. Press `r` on the Meetings board to request fresh events. A failed update leaves the last saved agenda intact. Check the source and the timestamp before relying on a saved meeting.

## Connect Google through Compos

1. Load [compos-google](https://github.com/compos-dev/compos-google) on the daemon. Use a Google Cloud project that has the [Calendar API enabled](https://console.cloud.google.com/apis/library/calendar-json.googleapis.com).
2. In [Google Auth Platform](https://console.cloud.google.com/auth/clients) choose **Create client** and **Desktop app**. Configure the consent screen and add your sign-in account as a test user if required. See the [Google Calendar quickstart](https://developers.google.com/workspace/calendar/api/quickstart/python).
3. Store the downloaded client JSON as `~/.compos/google-client.json` on the daemon host with mode 600. Keep it out of chat, the workspace and Git.
4. Run `:ComposGoogleConnect`. Choose **Read calendars only** for the Meetings board. To schedule events through Compos, choose the option to create, edit or delete events on calendars you own. Choose it again when reconnecting that account.
5. Select the Google account and review the consent screen. The browser must be able to reach the daemon's local callback. Compos handles the authorization code and token storage.
6. Run `:ComposMeetings` after granting access. Repeat sign-in for a second account if desired. An account connected in another app is not automatically authorized in Compos.

Both options request `calendar.readonly` plus `openid` and `email` for account identification. The scheduling option adds [`calendar.events.owned`](https://developers.google.com/workspace/calendar/api/auth). The Meetings board only reads events either way.

For external OAuth apps in **Testing**, [Google expires Calendar authorizations after seven days](https://support.google.com/cloud/answer/15549945). After publishing, reconnect each account to obtain a new grant. Access can still be revoked.

## Apple Calendar on macOS

1. Confirm that Calendar.app already shows the accounts you want to use.
2. In the Meetings workspace, run `:ComposCalendarConnect` in the terminal where you use Neovim.
3. Select **Request Calendar access** if you want to proceed. macOS may ask for permission. If you previously denied it, use **System Settings → Privacy & Security → Calendars** and check the app hosting the terminal.

This path uses Apple's Swift command line tools and EventKit. macOS requires full calendar access to read events. That grant also permits writes at the OS level. The adapter only lists events and has no calendar mutation functions. Opening a workspace and refreshing the agenda never request the grant. The helper runs on the machine hosting Neovim. Remote Linux sessions need another calendar source.

## Compos and Google

The default `auto` setting uses explicitly configured Compos Calendar sources first. Otherwise it checks for one Google account already connected to Compos. If neither exists, a local Mac can use an already authorized EventKit connection. A connection in ChatGPT or Firefox does not automatically supply Google credentials to the Compos daemon.

For [Compos Calendar](https://github.com/compos-dev/compos-calendar), check the native view with `M-x calendar`. The adapter reads the sources returned by `(calendar-sources)` and uses `(calendar-events FROM TO)`. The native macOS provider can report an attendee count without identities. The native Google provider may return email addresses alone. Use the direct EventKit or Google source below when you need the available display names.

The default dashboard reads the primary calendars of connected Google accounts when using the direct Google provider. If one fails, the previous agenda is retained. To restrict it to a single account, add this block to your existing setup.

```lua
require('compos').setup({
  calendar = {
    provider = 'google',
    account = 'work@example.org',
    days = 30,
    self_emails = { 'work@example.org', 'personal@example.org' },
  },
})
```

Use `auto`, `compos`, `google` or `eventkit` for the provider. Omit `account` except when selecting a connected Google account by email or Compos ID. The Google source reads the primary calendar through [events.list](https://developers.google.com/workspace/calendar/api/v3/reference/events/list) using GET. It expands recurring events and follows pagination. An ordinary refresh never requests new OAuth scopes or launches a browser. If you set up a new account in desktop Compos, review its own consent screen. That package can request access to services beyond Calendar.

## Data and limitations

- The time window includes ongoing events and future starts. The dashboard defaults to 30 days and the adapter accepts 1–90 days. Google responses longer than ten pages are rejected to avoid silently displaying an incomplete agenda.
- Meetings sharing an iCalendar UID and occurrence time appear once. Cancelled invitations, declined attendees, known self addresses and room resources are skipped where the provider supplies those flags. An email without a name stays unnamed.
- Meeting links use HTTPS. Video entry points and direct Meet links take precedence. A provider may only supply a calendar detail link.
- The adapter retains the timing, title, location, link and participant fields needed by the dashboard. It drops event descriptions, attachments and attendee comments. It sends no attendee data to a people-search service.
- The Compos Calendar package can return an empty list when a source fails. In that case the dashboard keeps its saved agenda and reports the uncertain result. The direct Google and EventKit sources can distinguish an empty calendar from a connection error.
