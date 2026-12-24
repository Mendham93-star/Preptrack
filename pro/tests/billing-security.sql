-- Only staging owner-billing project, no genuine clients. Transaction rolls back.
begin;
do $$ begin
 if exists(select 1 from public.pt_clients) then raise exception 'Requires empty staging ledger'; end if;
 if has_function_privilege('authenticated','public.pt_billing_cycle(date)','EXECUTE') then raise exception 'Browser can generate invoices'; end if;
 if has_table_privilege('authenticated','public.pt_outbox','INSERT') then raise exception 'Browser can enqueue email'; end if;
 if has_table_privilege('anon','public.pt_invoices','SELECT') then raise exception 'Anonymous invoice read possible'; end if;
end $$;
update public.pt_billing_settings set business_name='Fixture',business_address='Fixture',email='billing@example.invalid',payment_details='TEST ONLY',ready_to_issue=true where id=1;
insert into public.pt_clients(name,email,address,plan,monthly_amount,tax_rate,start_month) values('Test dealer','one@example.invalid, two@example.invalid','Fixture','Professional',39.99,0,'2027-02-01');
select public.pt_billing_cycle('2027-01-20');
select public.pt_billing_cycle('2027-01-20');
do $$ begin if (select count(*) from public.pt_outbox where kind='reminder')<>2 then raise exception 'Incorrect reminder deduplication'; end if; end $$;
select public.pt_billing_cycle('2027-02-01');
select public.pt_billing_cycle('2027-02-01');
do $$ begin
 if (select count(*) from public.pt_invoices)<>1 then raise exception 'Duplicate or missing invoice'; end if;
 if (select count(*) from public.pt_outbox where kind='invoice')<>2 then raise exception 'Incorrect recipient count'; end if;
 if (select total from public.pt_invoices)<>39.99 then raise exception 'Incorrect total'; end if;
end $$;
update public.pt_billing_settings set ready_to_issue=false where id=1;
do $$ begin if (select count(*) from public.pt_claim_billing_email(25))<>0 then raise exception 'Paused issuance claims email'; end if; end $$;
rollback;
