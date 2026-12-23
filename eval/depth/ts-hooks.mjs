// Lets plain Node load the web app's TypeScript core: relative imports written
// without an extension ("./depth") resolve to the .ts file. Used with
//   node --import ./eval/depth/register.mjs ...
export async function resolve(specifier, context, next) {
  if ((specifier.startsWith('./') || specifier.startsWith('../')) && !/\.[cm]?[jt]sx?$/.test(specifier)) {
    try {
      return await next(`${specifier}.ts`, context);
    } catch {
      // fall through to the normal resolution
    }
  }
  return next(specifier, context);
}
