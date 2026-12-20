# Updating bridgework (everything since the chords update)

Do these in order. Each takes a couple of minutes.

## 1. Database: run one file

In Supabase, open **SQL Editor**, click **New query**, paste everything from `supabase-catch-up.sql`, and click **Run**. Click **Run query** if it warns about destructive operations. You should see "Success. No rows returned."

It contains, in order: the storage permission fix, account limits (update 4), sharing songs with friends (update 6) and invite links (update 7). It's safe to run more than once. You don't need to run the separate update 4, 5, 6 or 7 files.

## 2. Server function: paste the new code

In Supabase, open **Edge Functions**, then **files**, then **Code**. Replace everything with `supabase/functions/files/index.ts` from this folder (open it with Notepad: right-click, Open with, Notepad), and click **Deploy**. This limits project zips to accounts with the unlock code.

## 3. App files: upload to GitHub

Upload everything in this folder to your repository, replacing the old files. Include the `icons`, `lib` and `supabase` folders.

## 4. Refresh

On a computer, open bridgework.fyi and press Ctrl + Shift + R. On a phone, close the app fully and open it again.
