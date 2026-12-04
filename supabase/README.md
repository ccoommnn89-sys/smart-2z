# SMART BIZ IQ — Supabase setup

This folder contains the database foundation for SMART BIZ IQ.

## Migration

Run `migrations/001_initial_schema.sql` in the Supabase project's SQL Editor, once, after creating the Supabase project.

It creates:
- Shops and shop memberships (owner, manager, cashier)
- Products and inventory movement history
- Customers
- Sales and sale line items
- Expenses and payments
- Row Level Security (RLS) policies for tenant isolation
- `create_shop(shop_name, shop_type)` to create a shop for the signed-in user

## Important security rules

- Keep Row Level Security enabled.
- The browser may use only the Supabase project URL and the publishable/anon key.
- Never put the `service_role` key in website code, GitHub, or Netlify client-side variables.
- Do not connect the website to real shop data until the migration has been applied and the access rules have been tested with two separate accounts.

## Current status

The migration is committed to GitHub but is **not yet applied to a live Supabase project**. The current website still stores its demo records in browser localStorage. Do not use it as the sole record of real business accounts until the cloud connection and backup process are implemented and tested.
