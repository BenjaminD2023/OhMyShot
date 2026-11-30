import { LaunchProps } from "@raycast/api";
import { runCommandURL } from "./ohmyshot";
import { runPresetURL } from "./url";

export default async function Command(props: LaunchProps<{ arguments: { preset: string } }>) {
  await runCommandURL((scheme) => runPresetURL(scheme, props.arguments.preset));
}
