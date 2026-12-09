-- הרשאות גישה לטבלאות (פרויקטים חדשים ב-Supabase לא נותנים אותן לבד)
grant usage on schema public to anon, authenticated;
grant select on public.settings to anon, authenticated;
grant select, insert, update, delete on public.settings, public.customers, public.orders to authenticated;
