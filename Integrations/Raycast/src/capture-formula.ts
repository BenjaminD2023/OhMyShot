import { runCommandURL } from "./ohmyshot";
import { captureFormulaURL } from "./url";

export default async function Command() {
  await runCommandURL(captureFormulaURL);
}
