import { makeBillingHandler } from './handler.mjs';
Deno.serve(makeBillingHandler({env:(name:string)=>Deno.env.get(name)||""}));
