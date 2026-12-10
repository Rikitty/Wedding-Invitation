# Wedding Invitation

Rachelle & Mitch · 12 February 2027 · Quezon City

A single-page wedding invitation website (`index.html`, no build step) with:

- an animated opening: the chibi couple meets beneath a dimensional, flower-covered garden arch, holds hands, and a sealed envelope appears
- save-the-date scratch card, countdown and add-to-calendar links
- love story, gallery, ceremony & reception details with schedule
- entourage, travel & FAQ, gift details
- RSVP form and guestbook

## Hosting with GitHub Pages

Settings → Pages → Source: "Deploy from a branch" → Branch: `main`, folder `/ (root)`.
The site will then be live at https://rikitty.github.io/Wedding-Invitation/.

## RSVP and guestbook storage (Supabase)

On GitHub Pages the RSVP form and guestbook save to Supabase (project `wmpjdnsmnkqjritwhzzw`).

- `supabase/schema.sql` creates the `rsvps`, `messages` and `couple_access` tables with row level security on and no direct
  public access. The site calls only these functions: `submit_rsvp`, `get_my_rsvp`, `post_message`, `list_messages`,
  `get_my_message`, `couple_rsvps`, `couple_messages` and `couple_delete_message`.
- The 50-seat limit is enforced in the database (`submit_rsvp`).
- Guests can read back only their own reply, identified by a random id kept in their browser.
- The couple sees the guest list and guestbook messages via "For the couple" in the footer, using a passcode stored only as a bcrypt hash. Messages can be deleted individually or downloaded as CSV.
- Run `supabase/004_couple_messages.sql` in the Supabase SQL Editor to enable couple message management.
- `index.html` needs the project's public anon/publishable key in `SB_KEY`. Never put the database password or the
  service_role/secret key in this repository.

## Mobile numbers, confirmation texts and the seat counter

1. In Supabase, open **SQL Editor**, paste `supabase/002_phone_sms_seats.sql` and run it. This adds the mobile number to RSVPs, the public seat counter (totals only) and the text-message sender.
2. Texts are sent through [Semaphore](https://semaphore.co). Create an account, buy credits, copy the API key, and run this one line in the SQL Editor:
   `select vault.create_secret('YOUR-SEMAPHORE-API-KEY', 'semaphore_api_key');`
   The key stays in Supabase Vault. Never put it in `index.html` or commit it.
3. Limits against abuse: one text per number every 10 minutes, 3 per reply per day, 300 per day in total. Every text is logged in the `sms_log` table.
