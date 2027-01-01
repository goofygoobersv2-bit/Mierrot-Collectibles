
ALTER TABLE public.settings
  ADD COLUMN IF NOT EXISTS delivery_config jsonb NOT NULL DEFAULT jsonb_build_object(
    'enabled', false,
    'default_fee', NULL,
    'default_eta_min_days', NULL,
    'default_eta_max_days', NULL,
    'zones', '[]'::jsonb,
    'preorder_message', 'Pre-order release dates are estimates and may change if the manufacturer or distributor updates the schedule.',
    'cancellation_policy', '',
    'refund_policy', ''
  );

ALTER TABLE public.orders
  ADD COLUMN IF NOT EXISTS subtotal numeric(12,2) NOT NULL DEFAULT 0,
  ADD COLUMN IF NOT EXISTS delivery_fee numeric(12,2) NOT NULL DEFAULT 0,
  ADD COLUMN IF NOT EXISTS delivery_zone text NOT NULL DEFAULT '',
  ADD COLUMN IF NOT EXISTS delivery_min_days integer,
  ADD COLUMN IF NOT EXISTS delivery_max_days integer;

UPDATE public.orders
SET subtotal = total
WHERE subtotal = 0 AND total <> 0;

REVOKE ALL ON FUNCTION public.place_order(jsonb,text,text,text,text,text,text) FROM PUBLIC, anon, authenticated;
DROP FUNCTION IF EXISTS public.place_order(jsonb,text,text,text,text,text,text);

CREATE OR REPLACE FUNCTION public.place_order(
  p_items jsonb,
  p_payment text,
  p_name text,
  p_phone text,
  p_address text,
  p_telegram text DEFAULT ''::text,
  p_proof text DEFAULT NULL::text,
  p_region text DEFAULT ''::text,
  p_city text DEFAULT ''::text
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
  v_item jsonb;
  v_product public.products%rowtype;
  v_qty integer;
  v_id uuid;
  v_subtotal numeric(12,2) := 0;
  v_delivery_fee numeric(12,2) := 0;
  v_total numeric(12,2) := 0;
  v_lines jsonb := '[]'::jsonb;
  v_code text;
  v_config jsonb := '{}'::jsonb;
  v_zone jsonb := NULL;
  v_zone_name text := '';
  v_eta_min integer := NULL;
  v_eta_max integer := NULL;
BEGIN
  IF p_items IS NULL
     OR jsonb_typeof(p_items) <> 'array'
     OR jsonb_array_length(p_items) = 0 THEN
    RAISE EXCEPTION 'Your cart is empty';
  END IF;

  IF nullif(trim(p_name), '') IS NULL
     OR nullif(trim(p_phone), '') IS NULL
     OR nullif(trim(p_address), '') IS NULL THEN
    RAISE EXCEPTION 'Customer details are incomplete';
  END IF;

  IF nullif(trim(p_region), '') IS NULL
     OR nullif(trim(p_city), '') IS NULL THEN
    RAISE EXCEPTION 'Choose your delivery state or region and city';
  END IF;

  IF p_payment NOT IN ('KBZPay','WavePay') THEN
    RAISE EXCEPTION 'Invalid payment method';
  END IF;

  IF NOT EXISTS (
    SELECT 1
    FROM public.settings s
    WHERE s.id = 1
      AND (
        (p_payment = 'KBZPay' AND nullif(trim(s.kbz_phone), '') IS NOT NULL)
        OR
        (p_payment = 'WavePay' AND nullif(trim(s.wave_phone), '') IS NOT NULL)
      )
  ) THEN
    RAISE EXCEPTION 'This payment method is unavailable';
  END IF;

  IF NOT EXISTS (
    SELECT 1
    FROM storage.objects o
    WHERE o.bucket_id = 'proofs'
      AND o.name = p_proof
  ) THEN
    RAISE EXCEPTION 'Payment screenshot was not uploaded';
  END IF;

  SELECT coalesce(s.delivery_config, '{}'::jsonb)
  INTO v_config
  FROM public.settings s
  WHERE s.id = 1;

  IF coalesce((v_config->>'enabled')::boolean, false) IS NOT TRUE THEN
    RAISE EXCEPTION 'Delivery pricing is not configured yet. Please contact the shop before placing your order.';
  END IF;

  SELECT z.zone
  INTO v_zone
  FROM jsonb_array_elements(coalesce(v_config->'zones', '[]'::jsonb)) AS z(zone)
  WHERE (
      nullif(trim(coalesce(z.zone->>'region', '')), '') IS NULL
      OR lower(trim(z.zone->>'region')) = lower(trim(p_region))
    )
    AND (
      jsonb_typeof(z.zone->'cities') IS DISTINCT FROM 'array'
      OR jsonb_array_length(z.zone->'cities') = 0
      OR EXISTS (
        SELECT 1
        FROM jsonb_array_elements_text(z.zone->'cities') AS c(city)
        WHERE lower(trim(c.city)) = lower(trim(p_city))
      )
    )
  ORDER BY
    CASE
      WHEN jsonb_typeof(z.zone->'cities') = 'array' AND jsonb_array_length(z.zone->'cities') > 0 THEN 0
      ELSE 1
    END,
    CASE WHEN nullif(trim(coalesce(z.zone->>'region', '')), '') IS NOT NULL THEN 0 ELSE 1 END
  LIMIT 1;

  IF v_zone IS NOT NULL THEN
    BEGIN
      v_delivery_fee := nullif(v_zone->>'fee', '')::numeric;
    EXCEPTION WHEN OTHERS THEN
      v_delivery_fee := NULL;
    END;
    v_zone_name := coalesce(nullif(trim(v_zone->>'name'), ''), trim(p_city) || ', ' || trim(p_region));
  END IF;

  IF v_delivery_fee IS NULL THEN
    BEGIN
      v_delivery_fee := nullif(v_config->>'default_fee', '')::numeric;
    EXCEPTION WHEN OTHERS THEN
      v_delivery_fee := NULL;
    END;
    IF v_delivery_fee IS NOT NULL THEN
      v_zone_name := 'Standard delivery';
    END IF;
  END IF;

  IF v_delivery_fee IS NULL OR v_delivery_fee < 0 THEN
    RAISE EXCEPTION 'Delivery fee is not configured for this destination. Please contact the shop before placing your order.';
  END IF;

  BEGIN
    v_eta_min := nullif(coalesce(v_zone->>'eta_min_days', v_config->>'default_eta_min_days'), '')::integer;
    v_eta_max := nullif(coalesce(v_zone->>'eta_max_days', v_config->>'default_eta_max_days'), '')::integer;
  EXCEPTION WHEN OTHERS THEN
    v_eta_min := NULL;
    v_eta_max := NULL;
  END;

  IF v_eta_min IS NOT NULL AND v_eta_max IS NOT NULL AND v_eta_min > v_eta_max THEN
    RAISE EXCEPTION 'Delivery estimate settings are invalid. Please contact the shop.';
  END IF;

  FOR v_item IN
    SELECT value FROM jsonb_array_elements(p_items)
  LOOP
    BEGIN
      v_id := (v_item->>'id')::uuid;
      v_qty := (v_item->>'qty')::integer;
    EXCEPTION WHEN OTHERS THEN
      RAISE EXCEPTION 'Invalid cart item';
    END;

    IF v_qty IS NULL OR v_qty < 1 OR v_qty > 100 THEN
      RAISE EXCEPTION 'Invalid item quantity';
    END IF;

    SELECT *
    INTO v_product
    FROM public.products
    WHERE id = v_id
    FOR UPDATE;

    IF NOT FOUND THEN
      RAISE EXCEPTION 'A figure in your cart is no longer available';
    END IF;

    IF v_product.status = 'soldout' THEN
      RAISE EXCEPTION '% is sold out', v_product.name;
    END IF;

    IF v_product.status = 'preorder'
       AND v_product.deadline IS NOT NULL
       AND v_product.deadline < current_date THEN
      RAISE EXCEPTION 'Pre-order for % is closed', v_product.name;
    END IF;

    IF v_product.quantity IS NOT NULL THEN
      IF v_product.quantity < v_qty THEN
        RAISE EXCEPTION 'Not enough stock for %', v_product.name;
      END IF;

      UPDATE public.products
      SET quantity = quantity - v_qty
      WHERE id = v_id;
    END IF;

    v_subtotal := v_subtotal + (v_product.price * v_qty);

    v_lines := v_lines || jsonb_build_array(
      jsonb_build_object(
        'id', v_product.id,
        'name', v_product.name,
        'series', v_product.series,
        'category', v_product.category,
        'price', v_product.price,
        'qty', v_qty,
        'image', v_product.image,
        'status', v_product.status
      )
    );
  END LOOP;

  v_total := v_subtotal + v_delivery_fee;

  v_code := 'MIR-' ||
    to_char(clock_timestamp(), 'YYMMDD') ||
    '-' ||
    upper(substr(replace(gen_random_uuid()::text, '-', ''), 1, 6));

  INSERT INTO public.orders (
    code, items, subtotal, delivery_fee, delivery_zone,
    delivery_min_days, delivery_max_days, total, payment,
    name, phone, address, telegram, proof
  )
  VALUES (
    v_code, v_lines, v_subtotal, v_delivery_fee, v_zone_name,
    v_eta_min, v_eta_max, v_total, p_payment,
    trim(p_name), trim(p_phone), trim(p_address),
    coalesce(p_telegram, ''), p_proof
  );

  RETURN jsonb_build_object(
    'code', v_code,
    'subtotal', v_subtotal,
    'delivery_fee', v_delivery_fee,
    'delivery_zone', v_zone_name,
    'eta_min_days', v_eta_min,
    'eta_max_days', v_eta_max,
    'total', v_total
  );
END;
$function$;

REVOKE ALL ON FUNCTION public.place_order(jsonb,text,text,text,text,text,text,text,text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.place_order(jsonb,text,text,text,text,text,text,text,text) TO anon, authenticated;
