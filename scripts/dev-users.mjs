// Adds sign-ins to the LOCAL stack for trying the Portal.
import { makeUser, PASSWORD } from "../tests/stack.mjs";
const USERS = [["system@example.test", "arya", "system_admin"], ["arya@example.test", "arya", "arya_admin"], ["state@example.test", "nsw", "state_admin"], ["officer@example.test", "nsw", "regatta_officer"], ["club@example.test", "smmc", "club_admin"], ["race@example.test", "smmc", "race_officer"], ["new@example.test"]];
for (const u of USERS) { await makeUser(...u); console.log(u[0], u[2] ?? "no role"); }
console.log(`Password: ${PASSWORD}`);
