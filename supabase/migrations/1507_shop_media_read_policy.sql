-- 1507: shop-media. Storage needs a SELECT policy to delete or replace an object, so editing members can
-- read their own company's folder through the API (the public URL already serves everyone).
DROP POLICY IF EXISTS shop_media_read ON storage.objects;
CREATE POLICY shop_media_read ON storage.objects FOR SELECT TO authenticated
  USING (bucket_id = 'shop-media' AND commerce.can_manage_media(name));
