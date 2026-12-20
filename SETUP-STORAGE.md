# Setting up cloud storage (Backblaze B2)

This lets demos sync between devices, friends play demos and clips you send them, and DAW project zips get backed up. It takes about 30–45 minutes. Do the steps in order.

## 1. Create a Backblaze account and bucket

1. Go to backblaze.com and sign up for **B2 Cloud Storage**. The first 10 GB are free.
2. In the left menu, open **Buckets** and click **Create a Bucket**.
   - **Bucket name:** something unique, like `bridgework-jonahwolk-audio`. Write it down.
   - **Files in Bucket are:** **Private**
   - Leave encryption and Object Lock as they are.
3. Click **Create a Bucket**. On the new bucket's card, find **Endpoint**, something like `s3.us-east-005.backblazeb2.com`. Write it down.

## 2. Create an access key

1. In the left menu, open **Application Keys** and click **Add a New Application Key**.
2. **Name:** `bridgework`. **Allow access to Bucket(s):** choose your new bucket. **Type of Access:** **Read and Write**. Leave the rest empty.
3. Click **Create New Key**. Copy the **keyID** and **applicationKey** right away. The applicationKey is shown only once.

Never put these in GitHub, `config.js`, or a chat. They only go into Supabase secrets in step 4.

## 3. Add the database update

In Supabase, open **SQL Editor**, click **New query**, paste everything from `supabase-update-3.sql`, and click **Run**. Click **Run query** if it warns about destructive operations.

## 4. Add the server function

1. In Supabase, open **Edge Functions** in the left sidebar.
2. Click **Deploy a new function**, then **Via Editor**.
3. Name it exactly `files`.
4. Delete the sample code, paste everything from `supabase/functions/files/index.ts`, and click **Deploy function**.
5. Open **Edge Functions**, then **Secrets** (sometimes under **Manage secrets**), and add these five:

| Name | Value |
|---|---|
| `B2_KEY_ID` | the keyID from step 2 |
| `B2_APP_KEY` | the applicationKey from step 2 |
| `B2_BUCKET` | your bucket name |
| `B2_ENDPOINT` | the endpoint, like `s3.us-east-005.backblazeb2.com` |
| `APP_ORIGIN` | `https://jonahwolk.github.io` |

## 5. Upload the new app files to GitHub

Upload everything in this folder to your repository, as before.

## 6. Turn on uploads from the app

1. Open bridgework and sign in with jonahwlk@gmail.com.
2. Open your name in the top right, then **Account and settings**.
3. Under **Cloud storage**, click **Set up storage permissions**. You should see "Storage permissions are set."

This tells Backblaze to accept uploads from your site, and to delete old copies of replaced files after a day so you don't pay for them.

**If it says your key can't change bucket settings:** in Backblaze, create a second, temporary key with access to **All** buckets and **Read and Write**. Add it in Supabase secrets as `B2_SETUP_KEY_ID` and `B2_SETUP_KEY`, then click the button again. Once it works, delete those two secrets and delete that temporary key in Backblaze.

## 7. Check it works

Add a demo to a song. The indicator in the top right shows **Uploading** with a percentage, and the demo gets an **In the cloud** tag. Open the same song on another device and it should play there too.

## Storage limits

Everyone gets 1 GB by default. To change someone's allowance, open **Table Editor**, then **profiles**, and edit `storage_limit_bytes`. For example, 5 GB is `5368709120`. Backblaze bills only beyond the free 10 GB, at about $6.95 per TB a month.

## If something goes wrong

Send a screenshot of the message. Supabase also logs each request: **Edge Functions**, then **files**, then **Logs**.
