# Setting up accounts

Do these once, in order. Steps 1–4 happen in Supabase; step 5 on GitHub.

## 1. Create the database

1. In your Supabase project, click **SQL Editor** in the left sidebar, then **New query**.
2. Open `supabase-setup.sql` from this folder, copy everything in it, and paste it into the editor.
3. Click **Run**. You should see "Success. No rows returned."

## 1b. Add usernames, friends and messages

1. Click **New query** again.
2. Open `supabase-update-2.sql`, copy everything, paste it in, and click **Run**.
3. Supabase warns about "destructive operations." That's expected; click **Run query**. You should see "Success. No rows returned."

## 2. Set your unlock code

The code that unlocks "3 demos per label" lives only in your database, scrambled, so it never appears in your public GitHub files.

1. Click **New query** again.
2. Paste this, with your own code between the quotes, then click **Run**:

   `select public.set_unlock_code('your code here');`

3. You should see "Unlock code saved." Delete the query afterwards so the code isn't left on screen.

To change the code later, run the same line with a new code. To see who unlocked it, open **Table Editor** and then **profiles**; the `per_label_unlocked` column shows it. To take it away from someone, set their `per_label_unlocked` and `per_label_on` to false.

## 3. Tell Supabase where the app lives

1. Go to **Authentication**, then **URL Configuration**.
2. Set **Site URL** to `https://jonahwolk.github.io/bridgework/`
3. Under **Redirect URLs**, add the same address. If you later use a custom domain, add that too.
4. Save.

This makes the links in confirmation and password-reset emails open bridgework.

## 4. Decide how sign-up emails work

Supabase's built-in email is only for testing. It sends just 2 emails an hour, and only to people on your Supabase team. Pick one:

- **For testing with friends right now:** Go to **Authentication**, then **Sign In / Providers**, open **Email**, and turn off **Confirm email**. People can sign up without an email link. Password-reset emails still only reach you until you do the next option.
- **Before inviting more people:** Set up a free email-sending service (Supabase lists options like Resend and Brevo) under **Authentication**, then **Emails**, then **SMTP Settings**, and turn **Confirm email** back on.

## 5. Upload the new files to GitHub

Upload everything in this folder to your repository, the same way as before. It replaces the old files. Upload the whole folder so nothing is missed.

`config.js` holds your project URL and publishable key. Both are meant to be public. Never put a secret key in it.

Installed copies on phones update by themselves the next time they open with an internet connection.

## Seeing how many people use bridgework

In Supabase, go to **Authentication**, then **Users**. Everyone who has signed up is listed there. The project's home page also shows **Monthly active users**.

## Cloud storage for demos and projects

After accounts work, follow `SETUP-STORAGE.md` to add Backblaze storage.

## Account limits

Run `supabase-update-4.sql` in the SQL Editor (after the storage update). It sets the limits: 20 songs, 5 demos and 2 WAV demos per song, and 1 GB for regular accounts; 40 songs, 10 demos and 4 WAV demos per song, and 1.5 GB for accounts that enter the unlock code. If you ran an earlier version of it, also run `supabase-update-5.sql`.

## Sharing songs with friends

Run `supabase-update-6.sql` in the SQL Editor. It lets you share a song with a friend as Full access, Edit without exports, or View lyrics only, from the song's Share button.

Also paste the newest `supabase/functions/files/index.ts` into the `files` Edge Function and deploy it again. It limits project zips to accounts with the unlock code.
