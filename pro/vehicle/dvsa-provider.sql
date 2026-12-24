-- Copy of Seacroft's proven GOV.UK DVSA MOT lookup adapter, for NEW dealer project only.
-- No credentials are included. Add credentials approved for this project to Vault.
create extension if not exists http with schema extensions;
create or replace function public.preptrack_dvsa_lookup(plate text)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $fn$
declare
  reg text := upper(regexp_replace(coalesce(plate,''),'[^a-zA-Z0-9]','','g'));
  cfg jsonb;
  cached jsonb;
  cache_id uuid;
  auth_reply extensions.http_response;
  api_reply extensions.http_response;
  access_token text;
  api_key text;
  vehicle jsonb;
  valid_seconds integer;
begin
  if current_user not in ('postgres','service_role') then
    return jsonb_build_object('status',403,'error','Service access only');
  end if;
  if reg !~ '^[A-Z0-9]{2,8}$' then
    return jsonb_build_object('status',400,'error','Invalid registration');
  end if;
  select jsonb_object_agg(name,decrypted_secret) into cfg from vault.decrypted_secrets
  where name in ('preptrack_dvsa_client_id','preptrack_dvsa_client_secret','preptrack_dvsa_api_key');
  api_key := cfg->>'preptrack_dvsa_api_key';
  if coalesce(api_key,'')='' or coalesce(cfg->>'preptrack_dvsa_client_id','')='' or coalesce(cfg->>'preptrack_dvsa_client_secret','')='' then
    return jsonb_build_object('status',503,'error','DVSA credentials are not configured');
  end if;
  -- Serialize only the token refresh; cached calls do not hold the lock.
  select id, decrypted_secret::jsonb into cache_id,cached
  from vault.decrypted_secrets where name='preptrack_dvsa_access_token_cache';
  if cached is null or coalesce((cached->>'expires_at')::timestamptz,'-infinity'::timestamptz) <= clock_timestamp() + interval '60 seconds' then
    perform pg_advisory_xact_lock(902804,6121);
    select id,decrypted_secret::jsonb into cache_id,cached
    from vault.decrypted_secrets where name='preptrack_dvsa_access_token_cache';
    if cached is null or coalesce((cached->>'expires_at')::timestamptz,'-infinity'::timestamptz) <= clock_timestamp() + interval '60 seconds' then
      auth_reply := extensions.http(('POST','https://login.microsoftonline.com/a455b827-244f-4c97-b5b4-ce5d13b4d00c/oauth2/v2.0/token',array[]::extensions.http_header[],'application/x-www-form-urlencoded',extensions.urlencode(jsonb_build_object('grant_type','client_credentials','client_id',cfg->>'preptrack_dvsa_client_id','client_secret',cfg->>'preptrack_dvsa_client_secret','scope','https://tapi.dvsa.gov.uk/.default')))::extensions.http_request);
      if auth_reply.status<>200 then
        return jsonb_build_object('status',503,'provider_status',auth_reply.status,'error','DVSA OAuth authentication failed');
      end if;
      access_token := auth_reply.content::jsonb->>'access_token';
      valid_seconds := (auth_reply.content::jsonb->>'expires_in')::integer;
      if coalesce(access_token,'')='' or coalesce(valid_seconds,0)<60 then return jsonb_build_object('status',502,'error','Invalid DVSA authentication response'); end if;
      cached := jsonb_build_object('token',access_token,'expires_at',clock_timestamp()+make_interval(secs=>least(valid_seconds,3600)));
      if cache_id is null then cache_id := vault.create_secret(cached::text,'preptrack_dvsa_access_token_cache','Short-lived OAuth token; encrypted at rest');
      else perform vault.update_secret(cache_id,cached::text); end if;
    end if;
  end if;
  access_token := cached->>'token';
  api_reply := extensions.http(('GET','https://history.mot.api.gov.uk/v1/trade/vehicles/registration/'||reg,array[extensions.http_header('Authorization','Bearer '||access_token),extensions.http_header('X-API-Key',api_key),extensions.http_header('Accept','application/json')],null,null)::extensions.http_request);
  if api_reply.status<>200 then
    if api_reply.status=401 and cache_id is not null then perform vault.update_secret(cache_id,jsonb_build_object('token','','expires_at',clock_timestamp())::text); end if;
    return jsonb_build_object('status',case when api_reply.status in (404,429) then api_reply.status else 502 end,'provider_status',api_reply.status,'error',case api_reply.status when 403 then 'DVSA API key rejected or not authorised' when 401 then 'DVSA access token rejected' when 404 then 'No DVSA vehicle record found' when 429 then 'DVSA request limit reached' else 'DVSA provider unavailable' end);
  end if;
  vehicle := api_reply.content::jsonb;
  if jsonb_typeof(vehicle)<>'object' then return jsonb_build_object('status',502,'error','Unexpected DVSA response'); end if;
  return jsonb_build_object('status',200,'vehicle',jsonb_build_object('registration',vehicle->'registration','make',vehicle->'make','model',vehicle->'model','primaryColour',vehicle->'primaryColour','fuelType',vehicle->'fuelType','registrationDate',vehicle->'registrationDate','firstUsedDate',vehicle->'firstUsedDate','manufactureDate',vehicle->'manufactureDate','motTests',coalesce(vehicle->'motTests','[]'::jsonb)));
exception when others then
  return jsonb_build_object('status',502,'error','DVSA service connection or response failed');
end
$fn$;
revoke all on function public.preptrack_dvsa_lookup(text) from public, anon, authenticated;
grant execute on function public.preptrack_dvsa_lookup(text) to service_role;
comment on function public.preptrack_dvsa_lookup(text) is 'Service-role-only DVSA lookup. Reads encrypted Vault credentials and caches OAuth tokens; never returns credentials or access tokens.';
