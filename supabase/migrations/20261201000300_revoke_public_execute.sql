-- Functions added after the last PUBLIC sweep: take away the default PUBLIC
-- execute grant (anon / authenticated keep the grants given explicitly).
revoke execute on function public.resolve_place_qr(text) from public;
revoke execute on function public.food_menu_for_restaurant(uuid) from public;
revoke execute on function private.mark_google_email_verified() from public;
