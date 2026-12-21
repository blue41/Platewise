/**
 * Web features that are built but switched off for now. Turning one on brings
 * its UI back; the code behind it stays in place.
 */
export const WEB_FEATURES = {
  /**
   * Phase 3: "Take Photo with LiDAR" hands off to the Platewise iOS app. The
   * web side is built (src/lib/lidarHandoff.ts) but not checked end to end on a
   * phone yet, so the menu item and the text that points to it are hidden.
   * Returning photos are still accepted.
   */
  lidarHandoff: false,
  /** The server owns the model choice, so the web app shows no Model picker and sends no model. */
  modelPicker: false,
} as const;

const NO_DEPTH_HELP =
  'No depth for this photo. For better portions, pick your plate size or put a card or coin in the shot; Claude also uses a card or coin it spots by itself.';

/** The scale-reference helper shown when no reference is picked and there is no depth. */
export function noDepthHelp(features: { lidarHandoff: boolean } = WEB_FEATURES): string {
  return features.lidarHandoff ? `${NO_DEPTH_HELP} On iPhone, Take Photo with LiDAR measures it with the Platewise app.` : NO_DEPTH_HELP;
}
