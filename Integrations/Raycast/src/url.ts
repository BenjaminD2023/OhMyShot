/**
 * The URL of an OhMyShot command: `<scheme>://<command>?<parameters>`, with CleanShot X's command names and
 * parameters. Values are percent-encoded, a space as %20 and a plus as %2B: the app reads the query as
 * URLComponents does, which never turns "+" into a space. Parameters with no value are left out.
 */
export function commandURL(
  scheme: string,
  command: string,
  parameters: Record<string, string | undefined> = {},
): string {
  const query = Object.entries(parameters)
    .filter((entry): entry is [string, string] => entry[1] !== undefined && entry[1] !== "")
    .map(([name, value]) => `${encodeURIComponent(name)}=${encodeURIComponent(value)}`)
    .join("&");
  return `${scheme}://${command}${query ? `?${query}` : ""}`;
}

export interface RegionParameters {
  x?: string;
  y?: string;
  width?: string;
  height?: string;
  display?: string;
}

function regionQuery(region: RegionParameters): Record<string, string | undefined> {
  return {
    x: region.x,
    y: region.y,
    width: region.width,
    height: region.height,
    display: region.display,
  };
}

export function annotateAreaURL(scheme: string, region: RegionParameters = {}): string {
  return commandURL(scheme, "annotate-area", regionQuery(region));
}

export function translateAreaURL(scheme: string, region: RegionParameters = {}): string {
  return commandURL(scheme, "translate-area", regionQuery(region));
}

function withoutParameters(command: string): (scheme: string) => string {
  return (scheme) => commandURL(scheme, command);
}

export const captureFormulaURL = withoutParameters("capture-formula");

export function runPresetURL(scheme: string, preset: string): string {
  const value = preset.trim();
  if (!value) throw new Error("Enter a preset name or UUID.");
  const isUUID = /^[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}$/i.test(value);
  return commandURL(scheme, "run-preset", isUUID ? { id: value } : { name: value });
}

export const pickColorURL = withoutParameters("pick-color");

export const measureURL = withoutParameters("measure");

export const drawOnScreenURL = withoutParameters("draw-on-screen");

export const screenGuidesURL = withoutParameters("screen-guides");

export const saveReplayURL = withoutParameters("save-replay");
