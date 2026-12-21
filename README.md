# bridgework

A songwriting notebook that runs entirely in your browser. Every song gets its own page for lyrics, demos, credits and a workflow checklist. It works on a computer and installs on a phone like an app.

## Put it online with GitHub Pages (needed for phones)

1. Create a new repository on GitHub.
2. Choose **Add file**, then **Upload files**, and drag in everything in this folder, including the `lib` and `icons` folders.
3. Go to **Settings**, then **Pages**. Under "Branch," choose **main** and **/ (root)**, then **Save**.
4. After a minute or two, GitHub shows your web address, something like `https://yourname.github.io/bridgework/`.

## Install it on your phone

Open your GitHub Pages address on your phone, then:

- **iPhone or iPad:** In Safari, tap the Share button, choose **Add to Home Screen**, then tap **Add**.
- **Android:** In Chrome, tap the ⋮ menu and choose **Install app** or **Add to Home screen**.

It opens full screen with its own icon and works offline after the first visit. The same steps are inside the app: tap your name in the top right corner, then **Install on your phone**.

On iPhone, use the Home Screen icon instead of a Safari tab. Safari can clear saved data for websites you haven't opened in about a week, but installed apps are exempt.

## Run it on a computer without hosting

Download this folder (on GitHub: green **Code** button, then **Download ZIP**), unzip it, and double-click **index.html**. Chrome, Edge and Firefox work best. Phones can't open it this way, so use the GitHub Pages address on phones.

## Where your songs are saved

With an account, songs sync to your account (see Accounts below). Without one, everything, including audio, documents and cover photos, is saved on the device and in the browser you use. Your phone and computer don't sync with each other, and clearing a browser's site data erases its songs.

Back up often. Tap your name in the top right corner and choose **Back up everything** to save one .zip with all your songs and files. **Restore a backup** loads it, on the same device or a different one. That's also how you move songs between your phone and computer. On a phone, saving opens the share sheet; choose **Save to Files** (iPhone) or a folder (Android).

## Updating

When you change the files on GitHub, open `sw.js` and raise the number in `bridgework-v29` (to v30, v31 and so on). That tells installed copies to download the new version. Your songs aren't affected.

## What's included

- Lyrics with color-coded sections, import from Word (.docx), PDF or pasted text, and version history
- Share songs with friends (Full access, Edit without exports, or View lyrics only), or send an invite link by text, the share sheet or a copied link. The link signs people up if they need it and adds the song for them.
- Chords above the lyrics (typed like [G], or pasted from chord sheets), drag to move them, transpose with automatic capo, and chord suggestions from the key and your demos. Show or hide chords per song.
- Demos with labels (vocals, instrumental, mixed, master and others), automatic version numbers, and export to MP3 or WAV in stereo or mono
- Bulk upload that sorts a batch of files into songs by name and date, asks when it isn't sure, and keeps unmatched files in song purgatory
- Folders for EPs, LPs and other projects, track order, and sorting by name, date, recent edits or status
- Song themes, including colors taken from the cover photo
- Workflow checklists, credits, and exporting a whole song as a .zip

## Accounts

bridgework can use free accounts so songs sync between devices. Setup is described in `SETUP-ACCOUNTS.md`.

- Signed in, your songs, lyrics, versions, checklists, folders and cover photos sync to your account. Changes made offline are saved on the device and sync when you're back online.
- Everyone picks a unique username when they sign up, and can change it later in settings.
- Add friends by username, accept or decline requests, chat, and send each other lyrics. The bell at the top shows new requests and messages, live. Only friends can message you.
- With cloud storage set up (see `SETUP-STORAGE.md`), demos sync between devices, friends can play demos and clips you send, and zipped DAW projects are backed up in each song's Projects tab.
- bridgework suggests each demo's key and tempo by listening to it on your device. You can use or ignore the suggestion.
- Account limits: 20 songs, 5 demos and 2 WAV demos per song (newest kept), and 1 GB of storage. An unlock code raises these to 40 songs, 10 demos and 4 WAV demos per song, and 1.5 GB. Extra WAV files can be converted to MP3 when they're added.
- New accounts get a short, skippable tour. Anyone can replay it from the menu under their name.
- You can still choose "Use bridgework without an account" to keep everything on one device.

To see how many people have signed up, open your Supabase project and go to **Authentication**, then **Users**.

## License

bridgework is free for personal use and other noncommercial purposes under the [PolyForm Noncommercial License 1.0.0](LICENSE). You can change it and share your changes for those purposes.

Selling bridgework, or using it in a paid product or service, needs a separate commercial license. Email jonahwlk@gmail.com to ask about one.

## Third-party code

These libraries are included in `lib/`, with their licenses in `lib/licenses/`:

- supabase-js 2.120.0 (MIT), for accounts and syncing
- fflate 0.8.2 (MIT), for zip files
- lamejs 1.2.1 (LGPL), for MP3 encoding
- mammoth 1.8.0 (BSD-2-Clause), for reading Word files
- pdf.js 3.11.174 (Apache 2.0), for reading PDFs
