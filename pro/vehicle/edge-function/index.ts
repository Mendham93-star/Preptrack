import { makeHandler } from './handler.mjs';
Deno.serve(makeHandler({env:(key:string)=>Deno.env.get(key)||""}));
