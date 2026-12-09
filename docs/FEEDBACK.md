# Feedback: set up the Google Sheet (one time, ~10 minutes)

The app's **Settings → Help → Send feedback** screen saves each note on the phone and
posts it to a Google Sheet when the phone has internet (DECISIONS #76). Until the two
GitHub secrets below exist, builds only save notes on the phone (they send once a build
with the secrets is installed, because the queue is kept).

## 1. Make the sheet and the script

1. Go to https://sheets.new and name the sheet **LoRaChat feedback**.
2. **Extensions → Apps Script**. Delete what's there and paste the script below.
3. Change `PUT-A-RANDOM-WORD-HERE` to a long random word (e.g. 20 letters and digits).
   Write it down: it is `FEEDBACK_TOKEN` in step 2.
4. Click **Deploy → New deployment** → gear icon → **Web app**.
   - Execute as: **Me**
   - Who has access: **Anyone**
5. Click **Deploy**, allow the permissions it asks for (Google warns because it's your own
   unverified script: **Advanced → Go to … (unsafe)** is fine here).
6. Copy the **Web app URL** (ends in `/exec`). It is `FEEDBACK_URL` in step 2.

```js
const TOKEN = 'PUT-A-RANDOM-WORD-HERE';
const HEADER = ['Received', 'Written on phone', 'Type', 'Feedback', 'Contact',
                'App', 'Firmware', 'Phone', 'ID'];

// Stops a note like "=IMPORTXML(...)" from running as a formula.
function safe(v, max) {
  const s = String(v == null ? '' : v).slice(0, max);
  return /^[=+\-@]/.test(s) ? "'" + s : s;
}

function doPost(e) {
  const d = JSON.parse(e.postData.contents);
  if (d.token !== TOKEN) return ContentService.createTextOutput('ignored');
  const lock = LockService.getScriptLock();
  lock.waitLock(10000);
  try {
    const sheet = SpreadsheetApp.getActiveSpreadsheet().getSheets()[0];
    if (sheet.getLastRow() === 0) sheet.appendRow(HEADER);
    // The app retries until it hears back, so skip a note it already sent.
    const rows = sheet.getLastRow() - 1;
    const ids = rows > 0 ? sheet.getRange(2, 9, rows, 1).getValues().flat() : [];
    if (ids.indexOf(d.id) === -1) {
      sheet.appendRow([new Date(), safe(d.created, 40), safe(d.kind, 20),
        safe(d.text, 1000), safe(d.contact, 100), safe(d.app, 20),
        safe(d.firmware, 20), safe(d.platform, 20), safe(d.id, 40)]);
    }
  } finally {
    lock.releaseLock();
  }
  return ContentService.createTextOutput('ok');
}
```

If you edit the script later: **Deploy → Manage deployments → pencil → Version: New
version → Deploy**. The URL stays the same.

## 2. Give the URL and token to the app builds

GitHub repo → **Settings → Secrets and variables → Actions → New repository secret**:

| Name | Value |
|---|---|
| `FEEDBACK_URL` | the Web app URL from step 1.6 |
| `FEEDBACK_TOKEN` | the random word from step 1.3 |

Then re-run the **Android app** and **iOS app (unsigned)** workflows (Actions → workflow →
Run workflow, or push any commit) and install the new build.

## 3. Check it works

1. In the app: Settings → Send feedback → pick **I want** → type `test` → Send.
2. Pass: "Thanks! Your feedback was sent." and a new row in the sheet within a few seconds.
3. Airplane mode on, send another → "Saved on your phone…". Airplane mode off, close and
   reopen the app → the row appears.

## Notes

- The token only stops random posts; someone who pulls apart the APK could find it. If the
  sheet gets spam, change `TOKEN` in the script and the secret, and rebuild.
- Sent per note: type, text, optional contact, app version, firmware version (if a board is
  connected), `android`/`iOS`, time written, random note id. Never the nickname, location,
  messages or keys.
