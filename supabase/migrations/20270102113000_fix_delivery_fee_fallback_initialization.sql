
DO $fix$
DECLARE
  v_definition text;
BEGIN
  SELECT pg_get_functiondef('public.place_order(jsonb,text,text,text,text,text,text,text,text)'::regprocedure)
  INTO v_definition;

  IF position('v_delivery_fee numeric(12,2) := 0;' IN v_definition) = 0 THEN
    RAISE EXCEPTION 'Expected delivery fee initializer was not found; refusing to change the function.';
  END IF;

  v_definition := replace(
    v_definition,
    'v_delivery_fee numeric(12,2) := 0;',
    'v_delivery_fee numeric(12,2) := NULL;'
  );
  EXECUTE v_definition;
END
$fix$;
