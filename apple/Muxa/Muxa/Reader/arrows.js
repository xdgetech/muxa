// Whether `element`, which has the focus, uses the left and right arrows itself.
// html.js also runs this inside the document's frame, so it stands alone.
function takesArrows(element) {
  return !!element && (element.isContentEditable || element.matches(
    "input:not([type=button], [type=submit], [type=reset], [type=checkbox], [type=file], [type=image]), textarea, select, audio, video, iframe, object, embed"));
}
