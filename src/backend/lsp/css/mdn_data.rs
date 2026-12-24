//! Compact static CSS/SCSS documentation data (milestone 15, #816).
//!
//! Tables are sorted by name so completion and hover resolve with zero
//! heap allocation per keystroke. Values are sorted alphabetically for prefix
//! range queries.

/// Static documentation for one CSS property.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct CssPropertyInfo {
    pub name: &'static str,
    pub syntax: &'static str,
    pub description: &'static str,
    pub values: &'static [&'static str],
}

/// Static documentation for a pseudo-class or pseudo-element.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct CssPseudoInfo {
    pub name: &'static str,
    pub description: &'static str,
}

/// Static documentation for a CSS at-rule.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct CssAtRuleInfo {
    pub name: &'static str,
    pub syntax: &'static str,
    pub description: &'static str,
}

/// CSS-wide keywords accepted by every property.
pub static CSS_GLOBAL_VALUES: &[&str] = &["inherit", "initial", "revert", "revert-layer", "unset"];

/// Sorted table of supported CSS properties.
pub static CSS_PROPERTIES: &[CssPropertyInfo] = &[
    CssPropertyInfo {
        name: "accent-color",
        syntax: "<color> | auto",
        description: "Sets the accent color used by form controls in the element.",
        values: &["auto"],
    },
    CssPropertyInfo {
        name: "align-content",
        syntax: "normal | start | end | center | stretch | space-between | space-around | space-evenly | baseline",
        description: "Aligns flex lines or grid tracks along the cross axis.",
        values: &[
            "baseline",
            "center",
            "end",
            "flex-end",
            "flex-start",
            "normal",
            "space-around",
            "space-between",
            "space-evenly",
            "start",
            "stretch",
        ],
    },
    CssPropertyInfo {
        name: "align-items",
        syntax: "normal | stretch | center | start | end | flex-start | flex-end | baseline",
        description: "Aligns flex items or grid items inside their line along the cross axis.",
        values: &[
            "baseline",
            "center",
            "end",
            "flex-end",
            "flex-start",
            "normal",
            "start",
            "stretch",
        ],
    },
    CssPropertyInfo {
        name: "align-self",
        syntax: "auto | normal | stretch | center | start | end | flex-start | flex-end | baseline",
        description: "Overrides the cross-axis alignment of a single flex or grid item.",
        values: &[
            "auto",
            "baseline",
            "center",
            "end",
            "flex-end",
            "flex-start",
            "normal",
            "start",
            "stretch",
        ],
    },
    CssPropertyInfo {
        name: "all",
        syntax: "initial | inherit | unset | revert | revert-layer",
        description: "Resets all CSS properties of the element except unicode-bidi and direction.",
        values: &["inherit", "initial", "revert", "revert-layer", "unset"],
    },
    CssPropertyInfo {
        name: "animation",
        syntax: "<name> <duration> <timing-function> <delay> <iteration-count> <direction> <fill-mode> <play-state>",
        description: "Shorthand for setting all animation longhand properties.",
        values: &["none"],
    },
    CssPropertyInfo {
        name: "animation-delay",
        syntax: "<time>",
        description: "Sets the delay before an animation starts.",
        values: &["0s"],
    },
    CssPropertyInfo {
        name: "animation-direction",
        syntax: "normal | reverse | alternate | alternate-reverse",
        description: "Sets whether an animation plays forwards, backwards or alternates direction.",
        values: &["alternate", "alternate-reverse", "normal", "reverse"],
    },
    CssPropertyInfo {
        name: "animation-duration",
        syntax: "<time>",
        description: "Sets how long one animation cycle lasts.",
        values: &["0s"],
    },
    CssPropertyInfo {
        name: "animation-fill-mode",
        syntax: "none | forwards | backwards | both",
        description: "Sets how styles are applied before and after an animation runs.",
        values: &["backwards", "both", "forwards", "none"],
    },
    CssPropertyInfo {
        name: "animation-iteration-count",
        syntax: "infinite | <number>",
        description: "Sets how many times an animation repeats.",
        values: &["infinite"],
    },
    CssPropertyInfo {
        name: "animation-name",
        syntax: "none | <keyframes-name>",
        description: "Specifies the name of the keyframes rule that animates the element.",
        values: &["none"],
    },
    CssPropertyInfo {
        name: "animation-play-state",
        syntax: "running | paused",
        description: "Sets whether an animation is running or paused.",
        values: &["paused", "running"],
    },
    CssPropertyInfo {
        name: "animation-timing-function",
        syntax: "ease | linear | ease-in | ease-out | ease-in-out | step-start | step-end | <cubic-bezier()> | <steps()>",
        description: "Describes how an animation progresses over each cycle.",
        values: &[
            "cubic-bezier",
            "ease",
            "ease-in",
            "ease-in-out",
            "ease-out",
            "linear",
            "step-end",
            "step-start",
            "steps",
        ],
    },
    CssPropertyInfo {
        name: "appearance",
        syntax: "none | auto | textfield | button | checkbox | radio | menulist | listbox",
        description: "Controls whether native operating-system styling is used for form controls.",
        values: &[
            "auto",
            "button",
            "checkbox",
            "listbox",
            "menulist",
            "none",
            "radio",
            "textfield",
        ],
    },
    CssPropertyInfo {
        name: "aspect-ratio",
        syntax: "auto | <ratio>",
        description: "Sets a preferred width-to-height ratio for the box.",
        values: &["auto"],
    },
    CssPropertyInfo {
        name: "backdrop-filter",
        syntax: "none | <filter-function-list>",
        description: "Applies graphical filters to the area behind an element.",
        values: &[
            "blur",
            "brightness",
            "contrast",
            "drop-shadow",
            "grayscale",
            "hue-rotate",
            "invert",
            "none",
            "opacity",
            "saturate",
            "sepia",
        ],
    },
    CssPropertyInfo {
        name: "backface-visibility",
        syntax: "visible | hidden",
        description: "Sets whether the back face of a transformed element is visible.",
        values: &["hidden", "visible"],
    },
    CssPropertyInfo {
        name: "background",
        syntax: "<color> <image> <position> / <size> <repeat> <origin> <clip> <attachment>",
        description: "Shorthand for setting all background properties.",
        values: &["none", "transparent"],
    },
    CssPropertyInfo {
        name: "background-attachment",
        syntax: "scroll | fixed | local",
        description: "Sets whether the background image scrolls with the document or its container.",
        values: &["fixed", "local", "scroll"],
    },
    CssPropertyInfo {
        name: "background-blend-mode",
        syntax: "normal | multiply | screen | overlay | darken | lighten | color-dodge | color-burn | hard-light | soft-light | difference | exclusion | hue | saturation | color | luminosity",
        description: "Sets how background images and colors blend with each other.",
        values: &[
            "color",
            "color-burn",
            "color-dodge",
            "darken",
            "difference",
            "exclusion",
            "hard-light",
            "hue",
            "lighten",
            "luminosity",
            "multiply",
            "normal",
            "overlay",
            "saturate",
            "screen",
            "soft-light",
        ],
    },
    CssPropertyInfo {
        name: "background-clip",
        syntax: "border-box | padding-box | content-box | text",
        description: "Sets how far the element's background extends.",
        values: &["border-box", "content-box", "padding-box", "text"],
    },
    CssPropertyInfo {
        name: "background-color",
        syntax: "<color>",
        description: "Sets the background color of the element.",
        values: &["transparent"],
    },
    CssPropertyInfo {
        name: "background-image",
        syntax: "none | <image>",
        description: "Sets one or more background images on the element.",
        values: &["none"],
    },
    CssPropertyInfo {
        name: "background-origin",
        syntax: "border-box | padding-box | content-box",
        description: "Sets the positioning area of the background.",
        values: &["border-box", "content-box", "padding-box"],
    },
    CssPropertyInfo {
        name: "background-position",
        syntax: "left | right | top | bottom | center | <length-percentage>",
        description: "Sets the initial position of each background image.",
        values: &["bottom", "center", "left", "right", "top"],
    },
    CssPropertyInfo {
        name: "background-repeat",
        syntax: "repeat | repeat-x | repeat-y | no-repeat | space | round",
        description: "Sets how background images tile across the element.",
        values: &[
            "no-repeat",
            "repeat",
            "repeat-x",
            "repeat-y",
            "round",
            "space",
        ],
    },
    CssPropertyInfo {
        name: "background-size",
        syntax: "auto | cover | contain | <length-percentage>",
        description: "Sets the size of background images.",
        values: &["auto", "contain", "cover"],
    },
    CssPropertyInfo {
        name: "block-size",
        syntax: "auto | <length-percentage>",
        description: "Sets the width or height of the element in the block direction.",
        values: &["auto"],
    },
    CssPropertyInfo {
        name: "border",
        syntax: "<line-width> <line-style> <color>",
        description: "Shorthand for setting the width, style and color of all four borders.",
        values: &["none"],
    },
    CssPropertyInfo {
        name: "border-block",
        syntax: "<line-width> <line-style> <color>",
        description: "Shorthand for the logical block-start and block-end borders.",
        values: &["none"],
    },
    CssPropertyInfo {
        name: "border-block-color",
        syntax: "<color>",
        description: "Sets the color of the logical block-start and block-end borders.",
        values: &["currentcolor"],
    },
    CssPropertyInfo {
        name: "border-block-end",
        syntax: "<line-width> <line-style> <color>",
        description: "Shorthand for the logical block-end border.",
        values: &["none"],
    },
    CssPropertyInfo {
        name: "border-block-start",
        syntax: "<line-width> <line-style> <color>",
        description: "Shorthand for the logical block-start border.",
        values: &["none"],
    },
    CssPropertyInfo {
        name: "border-block-style",
        syntax: "none | hidden | dotted | dashed | solid | double | groove | ridge | inset | outset",
        description: "Sets the style of the logical block-start and block-end borders.",
        values: &[
            "dashed", "dotted", "double", "groove", "hidden", "inset", "none", "outset", "ridge",
            "solid",
        ],
    },
    CssPropertyInfo {
        name: "border-block-width",
        syntax: "<line-width>",
        description: "Sets the width of the logical block-start and block-end borders.",
        values: &["medium", "thick", "thin"],
    },
    CssPropertyInfo {
        name: "border-bottom",
        syntax: "<line-width> <line-style> <color>",
        description: "Shorthand for the bottom border.",
        values: &["none"],
    },
    CssPropertyInfo {
        name: "border-bottom-color",
        syntax: "<color>",
        description: "Sets the color of the bottom border.",
        values: &["currentcolor", "transparent"],
    },
    CssPropertyInfo {
        name: "border-bottom-left-radius",
        syntax: "<length-percentage>",
        description: "Sets the rounding of the bottom-left corner.",
        values: &["0"],
    },
    CssPropertyInfo {
        name: "border-bottom-right-radius",
        syntax: "<length-percentage>",
        description: "Sets the rounding of the bottom-right corner.",
        values: &["0"],
    },
    CssPropertyInfo {
        name: "border-bottom-style",
        syntax: "none | hidden | dotted | dashed | solid | double | groove | ridge | inset | outset",
        description: "Sets the line style of the bottom border.",
        values: &[
            "dashed", "dotted", "double", "groove", "hidden", "inset", "none", "outset", "ridge",
            "solid",
        ],
    },
    CssPropertyInfo {
        name: "border-bottom-width",
        syntax: "<line-width>",
        description: "Sets the width of the bottom border.",
        values: &["medium", "thick", "thin"],
    },
    CssPropertyInfo {
        name: "border-collapse",
        syntax: "separate | collapse",
        description: "Sets whether table borders are collapsed into a single border.",
        values: &["collapse", "separate"],
    },
    CssPropertyInfo {
        name: "border-color",
        syntax: "<color>",
        description: "Sets the color of all four borders.",
        values: &["currentcolor", "transparent"],
    },
    CssPropertyInfo {
        name: "border-image",
        syntax: "<source> <slice> / <width> / <outset> <repeat>",
        description: "Shorthand for setting an image as the border of an element.",
        values: &["none"],
    },
    CssPropertyInfo {
        name: "border-inline",
        syntax: "<line-width> <line-style> <color>",
        description: "Shorthand for the logical inline-start and inline-end borders.",
        values: &["none"],
    },
    CssPropertyInfo {
        name: "border-inline-color",
        syntax: "<color>",
        description: "Sets the color of the logical inline-start and inline-end borders.",
        values: &["currentcolor"],
    },
    CssPropertyInfo {
        name: "border-inline-end",
        syntax: "<line-width> <line-style> <color>",
        description: "Shorthand for the logical inline-end border.",
        values: &["none"],
    },
    CssPropertyInfo {
        name: "border-inline-start",
        syntax: "<line-width> <line-style> <color>",
        description: "Shorthand for the logical inline-start border.",
        values: &["none"],
    },
    CssPropertyInfo {
        name: "border-inline-style",
        syntax: "none | hidden | dotted | dashed | solid | double | groove | ridge | inset | outset",
        description: "Sets the style of the logical inline-start and inline-end borders.",
        values: &[
            "dashed", "dotted", "double", "groove", "hidden", "inset", "none", "outset", "ridge",
            "solid",
        ],
    },
    CssPropertyInfo {
        name: "border-inline-width",
        syntax: "<line-width>",
        description: "Sets the width of the logical inline-start and inline-end borders.",
        values: &["medium", "thick", "thin"],
    },
    CssPropertyInfo {
        name: "border-left",
        syntax: "<line-width> <line-style> <color>",
        description: "Shorthand for the left border.",
        values: &["none"],
    },
    CssPropertyInfo {
        name: "border-left-color",
        syntax: "<color>",
        description: "Sets the color of the left border.",
        values: &["currentcolor", "transparent"],
    },
    CssPropertyInfo {
        name: "border-left-style",
        syntax: "none | hidden | dotted | dashed | solid | double | groove | ridge | inset | outset",
        description: "Sets the line style of the left border.",
        values: &[
            "dashed", "dotted", "double", "groove", "hidden", "inset", "none", "outset", "ridge",
            "solid",
        ],
    },
    CssPropertyInfo {
        name: "border-left-width",
        syntax: "<line-width>",
        description: "Sets the width of the left border.",
        values: &["medium", "thick", "thin"],
    },
    CssPropertyInfo {
        name: "border-radius",
        syntax: "<length-percentage>",
        description: "Sets the rounded corners of the element's border box.",
        values: &["0"],
    },
    CssPropertyInfo {
        name: "border-right",
        syntax: "<line-width> <line-style> <color>",
        description: "Shorthand for the right border.",
        values: &["none"],
    },
    CssPropertyInfo {
        name: "border-right-color",
        syntax: "<color>",
        description: "Sets the color of the right border.",
        values: &["currentcolor", "transparent"],
    },
    CssPropertyInfo {
        name: "border-right-style",
        syntax: "none | hidden | dotted | dashed | solid | double | groove | ridge | inset | outset",
        description: "Sets the line style of the right border.",
        values: &[
            "dashed", "dotted", "double", "groove", "hidden", "inset", "none", "outset", "ridge",
            "solid",
        ],
    },
    CssPropertyInfo {
        name: "border-right-width",
        syntax: "<line-width>",
        description: "Sets the width of the right border.",
        values: &["medium", "thick", "thin"],
    },
    CssPropertyInfo {
        name: "border-spacing",
        syntax: "<length>",
        description: "Sets the distance between adjacent table cell borders.",
        values: &["0"],
    },
    CssPropertyInfo {
        name: "border-style",
        syntax: "none | hidden | dotted | dashed | solid | double | groove | ridge | inset | outset",
        description: "Sets the line style of all four borders.",
        values: &[
            "dashed", "dotted", "double", "groove", "hidden", "inset", "none", "outset", "ridge",
            "solid",
        ],
    },
    CssPropertyInfo {
        name: "border-top",
        syntax: "<line-width> <line-style> <color>",
        description: "Shorthand for the top border.",
        values: &["none"],
    },
    CssPropertyInfo {
        name: "border-top-color",
        syntax: "<color>",
        description: "Sets the color of the top border.",
        values: &["currentcolor", "transparent"],
    },
    CssPropertyInfo {
        name: "border-top-left-radius",
        syntax: "<length-percentage>",
        description: "Sets the rounding of the top-left corner.",
        values: &["0"],
    },
    CssPropertyInfo {
        name: "border-top-right-radius",
        syntax: "<length-percentage>",
        description: "Sets the rounding of the top-right corner.",
        values: &["0"],
    },
    CssPropertyInfo {
        name: "border-top-style",
        syntax: "none | hidden | dotted | dashed | solid | double | groove | ridge | inset | outset",
        description: "Sets the line style of the top border.",
        values: &[
            "dashed", "dotted", "double", "groove", "hidden", "inset", "none", "outset", "ridge",
            "solid",
        ],
    },
    CssPropertyInfo {
        name: "border-top-width",
        syntax: "<line-width>",
        description: "Sets the width of the top border.",
        values: &["medium", "thick", "thin"],
    },
    CssPropertyInfo {
        name: "border-width",
        syntax: "<line-width>",
        description: "Sets the width of all four borders.",
        values: &["medium", "thick", "thin"],
    },
    CssPropertyInfo {
        name: "bottom",
        syntax: "auto | <length-percentage>",
        description: "Sets the distance between the bottom edge of the box and its containing block.",
        values: &["auto"],
    },
    CssPropertyInfo {
        name: "box-decoration-break",
        syntax: "slice | clone",
        description: "Sets how box decorations behave when the box is split across pages or lines.",
        values: &["clone", "slice"],
    },
    CssPropertyInfo {
        name: "box-shadow",
        syntax: "none | <shadow>",
        description: "Attaches one or more shadows to the element's box.",
        values: &["none"],
    },
    CssPropertyInfo {
        name: "box-sizing",
        syntax: "content-box | border-box",
        description: "Sets how width and height are calculated including padding and borders.",
        values: &["border-box", "content-box"],
    },
    CssPropertyInfo {
        name: "break-after",
        syntax: "auto | avoid | always | all | avoid-page | page | left | right | column",
        description: "Sets page or column break behavior after the generated box.",
        values: &[
            "all",
            "always",
            "auto",
            "avoid",
            "avoid-page",
            "column",
            "left",
            "page",
            "right",
        ],
    },
    CssPropertyInfo {
        name: "break-before",
        syntax: "auto | avoid | always | all | avoid-page | page | left | right | column",
        description: "Sets page or column break behavior before the generated box.",
        values: &[
            "all",
            "always",
            "auto",
            "avoid",
            "avoid-page",
            "column",
            "left",
            "page",
            "right",
        ],
    },
    CssPropertyInfo {
        name: "break-inside",
        syntax: "auto | avoid | avoid-page | avoid-column",
        description: "Sets whether page or column breaks are allowed inside the box.",
        values: &["auto", "avoid", "avoid-column", "avoid-page"],
    },
    CssPropertyInfo {
        name: "caption-side",
        syntax: "top | bottom | block-start | block-end",
        description: "Sets the placement of a table caption.",
        values: &["block-end", "block-start", "bottom", "top"],
    },
    CssPropertyInfo {
        name: "caret-color",
        syntax: "auto | <color>",
        description: "Sets the color of the insertion caret in editable elements.",
        values: &["auto"],
    },
    CssPropertyInfo {
        name: "clear",
        syntax: "none | left | right | both | inline-start | inline-end",
        description: "Sets whether an element must be moved below preceding floating elements.",
        values: &[
            "both",
            "inline-end",
            "inline-start",
            "left",
            "none",
            "right",
        ],
    },
    CssPropertyInfo {
        name: "clip-path",
        syntax: "none | <basic-shape> | <geometry-box>",
        description: "Creates a clipping region that limits which parts of the element are visible.",
        values: &["circle", "ellipse", "inset", "none", "polygon"],
    },
    CssPropertyInfo {
        name: "color",
        syntax: "<color>",
        description: "Sets the foreground text color of the element.",
        values: &["currentcolor"],
    },
    CssPropertyInfo {
        name: "color-scheme",
        syntax: "normal | light | dark | only",
        description: "Indicates which color schemes the element can render comfortably.",
        values: &["dark", "light", "normal", "only"],
    },
    CssPropertyInfo {
        name: "column-count",
        syntax: "auto | <integer>",
        description: "Sets the number of columns in a multi-column layout.",
        values: &["auto"],
    },
    CssPropertyInfo {
        name: "column-fill",
        syntax: "auto | balance | balance-all",
        description: "Sets how content fills columns in a multi-column container.",
        values: &["auto", "balance", "balance-all"],
    },
    CssPropertyInfo {
        name: "column-gap",
        syntax: "normal | <length-percentage>",
        description: "Sets the gap between columns in multi-column, flex and grid layouts.",
        values: &["normal"],
    },
    CssPropertyInfo {
        name: "column-rule",
        syntax: "<line-width> <line-style> <color>",
        description: "Shorthand for the rule drawn between columns.",
        values: &["none"],
    },
    CssPropertyInfo {
        name: "column-span",
        syntax: "none | all",
        description: "Sets whether an element spans across all columns.",
        values: &["all", "none"],
    },
    CssPropertyInfo {
        name: "column-width",
        syntax: "auto | <length>",
        description: "Sets the ideal width of columns in a multi-column layout.",
        values: &["auto"],
    },
    CssPropertyInfo {
        name: "columns",
        syntax: "<column-width> <column-count>",
        description: "Shorthand for setting column-width and column-count.",
        values: &["auto"],
    },
    CssPropertyInfo {
        name: "contain",
        syntax: "none | strict | content | size | inline-size | layout | paint | style",
        description: "Indicates that an element's subtree is independent from the rest of the page.",
        values: &[
            "content",
            "inline-size",
            "layout",
            "none",
            "paint",
            "size",
            "strict",
            "style",
        ],
    },
    CssPropertyInfo {
        name: "container",
        syntax: "<name> / <type>",
        description: "Shorthand for setting container-name and container-type.",
        values: &["inline-size", "normal", "size"],
    },
    CssPropertyInfo {
        name: "container-name",
        syntax: "none | <custom-ident>",
        description: "Sets a name used by container queries to select the element.",
        values: &["none"],
    },
    CssPropertyInfo {
        name: "container-type",
        syntax: "normal | size | inline-size",
        description: "Establishes the element as a query container for size containment.",
        values: &["inline-size", "normal", "size"],
    },
    CssPropertyInfo {
        name: "content",
        syntax: "normal | none | <string> | <image> | counter() | attr()",
        description: "Replaces content with generated values in pseudo-elements.",
        values: &["none", "normal"],
    },
    CssPropertyInfo {
        name: "counter-increment",
        syntax: "none | <counter-name> <integer>",
        description: "Changes the value of one or more CSS counters.",
        values: &["none"],
    },
    CssPropertyInfo {
        name: "counter-reset",
        syntax: "none | <counter-name> <integer>",
        description: "Creates or resets one or more CSS counters.",
        values: &["none"],
    },
    CssPropertyInfo {
        name: "cursor",
        syntax: "auto | default | pointer | move | text | wait | help | progress | not-allowed | grab | grabbing | crosshair | zoom-in | zoom-out | none",
        description: "Sets the mouse cursor shown when pointing at the element.",
        values: &[
            "alias",
            "all-scroll",
            "auto",
            "cell",
            "col-resize",
            "context-menu",
            "copy",
            "crosshair",
            "default",
            "e-resize",
            "grab",
            "grabbing",
            "help",
            "move",
            "n-resize",
            "ne-resize",
            "no-drop",
            "none",
            "not-allowed",
            "pointer",
            "progress",
            "row-resize",
            "s-resize",
            "se-resize",
            "sw-resize",
            "text",
            "vertical-text",
            "w-resize",
            "wait",
            "zoom-in",
            "zoom-out",
        ],
    },
    CssPropertyInfo {
        name: "direction",
        syntax: "ltr | rtl",
        description: "Sets the base text directionality of block-level elements.",
        values: &["ltr", "rtl"],
    },
    CssPropertyInfo {
        name: "display",
        syntax: "block | inline | inline-block | flex | inline-flex | grid | inline-grid | flow-root | none | contents | table | list-item",
        description: "Sets the display type of an element and its inner and outer layout.",
        values: &[
            "block",
            "contents",
            "flex",
            "flow-root",
            "grid",
            "inline",
            "inline-block",
            "inline-flex",
            "inline-grid",
            "inline-table",
            "list-item",
            "none",
            "table",
            "table-caption",
            "table-cell",
            "table-column",
            "table-column-group",
            "table-footer-group",
            "table-header-group",
            "table-row",
            "table-row-group",
        ],
    },
    CssPropertyInfo {
        name: "empty-cells",
        syntax: "show | hide",
        description: "Sets whether borders and backgrounds are drawn around empty table cells.",
        values: &["hide", "show"],
    },
    CssPropertyInfo {
        name: "filter",
        syntax: "none | <filter-function-list>",
        description: "Applies graphical effects such as blur or color shifting to the element.",
        values: &[
            "blur",
            "brightness",
            "contrast",
            "drop-shadow",
            "grayscale",
            "hue-rotate",
            "invert",
            "none",
            "opacity",
            "saturate",
            "sepia",
        ],
    },
    CssPropertyInfo {
        name: "flex",
        syntax: "none | auto | <flex-grow> <flex-shrink> <flex-basis>",
        description: "Shorthand for setting flex-grow, flex-shrink and flex-basis.",
        values: &["auto", "none"],
    },
    CssPropertyInfo {
        name: "flex-basis",
        syntax: "auto | content | <width>",
        description: "Sets the initial main size of a flex item.",
        values: &["auto", "content"],
    },
    CssPropertyInfo {
        name: "flex-direction",
        syntax: "row | row-reverse | column | column-reverse",
        description: "Sets the main axis direction of a flex container.",
        values: &["column", "column-reverse", "row", "row-reverse"],
    },
    CssPropertyInfo {
        name: "flex-flow",
        syntax: "<flex-direction> <flex-wrap>",
        description: "Shorthand for flex-direction and flex-wrap.",
        values: &["column", "nowrap", "row", "wrap", "wrap-reverse"],
    },
    CssPropertyInfo {
        name: "flex-grow",
        syntax: "<number>",
        description: "Sets the flex grow factor of a flex item.",
        values: &["0", "1"],
    },
    CssPropertyInfo {
        name: "flex-shrink",
        syntax: "<number>",
        description: "Sets the flex shrink factor of a flex item.",
        values: &["0", "1"],
    },
    CssPropertyInfo {
        name: "flex-wrap",
        syntax: "nowrap | wrap | wrap-reverse",
        description: "Sets whether flex items wrap onto multiple lines.",
        values: &["nowrap", "wrap", "wrap-reverse"],
    },
    CssPropertyInfo {
        name: "float",
        syntax: "none | left | right | inline-start | inline-end",
        description: "Places the element on the left or right side of its container.",
        values: &["inline-end", "inline-start", "left", "none", "right"],
    },
    CssPropertyInfo {
        name: "font",
        syntax: "<font-style> <font-variant> <font-weight> <font-size> / <line-height> <font-family>",
        description: "Shorthand for setting font properties.",
        values: &[
            "caption",
            "icon",
            "menu",
            "message-box",
            "small-caption",
            "status-bar",
        ],
    },
    CssPropertyInfo {
        name: "font-family",
        syntax: "<family-name> | <generic-family>",
        description: "Sets the prioritized list of font families for text.",
        values: &[
            "cursive",
            "fantasy",
            "monospace",
            "sans-serif",
            "serif",
            "system-ui",
        ],
    },
    CssPropertyInfo {
        name: "font-feature-settings",
        syntax: "normal | <feature-tag>",
        description: "Controls advanced OpenType features in text.",
        values: &["normal"],
    },
    CssPropertyInfo {
        name: "font-kerning",
        syntax: "auto | normal | none",
        description: "Controls whether kerning information stored in the font is used.",
        values: &["auto", "none", "normal"],
    },
    CssPropertyInfo {
        name: "font-optical-sizing",
        syntax: "auto | none",
        description: "Controls whether optical sizing is enabled for variable fonts.",
        values: &["auto", "none"],
    },
    CssPropertyInfo {
        name: "font-size",
        syntax: "xx-small | x-small | small | medium | large | x-large | xx-large | smaller | larger | <length-percentage>",
        description: "Sets the size of the font.",
        values: &[
            "large", "larger", "medium", "small", "smaller", "x-large", "x-small", "xx-large",
            "xx-small",
        ],
    },
    CssPropertyInfo {
        name: "font-size-adjust",
        syntax: "none | <number>",
        description: "Adjusts the font size to maintain legibility across font fallbacks.",
        values: &["none"],
    },
    CssPropertyInfo {
        name: "font-stretch",
        syntax: "normal | ultra-condensed | extra-condensed | condensed | semi-condensed | semi-expanded | expanded | extra-expanded | ultra-expanded",
        description: "Selects a normal, condensed or expanded face from a font family.",
        values: &[
            "condensed",
            "expanded",
            "extra-condensed",
            "extra-expanded",
            "normal",
            "semi-condensed",
            "semi-expanded",
            "ultra-condensed",
            "ultra-expanded",
        ],
    },
    CssPropertyInfo {
        name: "font-style",
        syntax: "normal | italic | oblique",
        description: "Sets whether text is upright, italic or oblique.",
        values: &["italic", "normal", "oblique"],
    },
    CssPropertyInfo {
        name: "font-synthesis",
        syntax: "none | weight | style | small-caps | position",
        description: "Controls which missing font faces may be synthesized by the browser.",
        values: &["none", "position", "small-caps", "style", "weight"],
    },
    CssPropertyInfo {
        name: "font-variant",
        syntax: "normal | none | small-caps | all-small-caps | petite-caps | all-petite-caps | unicase | titling-caps",
        description: "Shorthand for setting font-variant sub-properties.",
        values: &[
            "all-petite-caps",
            "all-small-caps",
            "none",
            "normal",
            "petite-caps",
            "small-caps",
            "titling-caps",
            "unicase",
        ],
    },
    CssPropertyInfo {
        name: "font-variation-settings",
        syntax: "normal | <variation-setting>",
        description: "Controls low-level variable font axes.",
        values: &["normal"],
    },
    CssPropertyInfo {
        name: "font-weight",
        syntax: "normal | bold | bolder | lighter | <number>",
        description: "Sets the weight or thickness of the font.",
        values: &[
            "100", "200", "300", "400", "500", "600", "700", "800", "900", "bold", "bolder",
            "lighter", "normal",
        ],
    },
    CssPropertyInfo {
        name: "forced-color-adjust",
        syntax: "auto | none | preserve-parent-color",
        description: "Controls whether the browser may override colors for forced color modes.",
        values: &["auto", "none", "preserve-parent-color"],
    },
    CssPropertyInfo {
        name: "gap",
        syntax: "<row-gap> <column-gap>",
        description: "Shorthand for row-gap and column-gap.",
        values: &["normal"],
    },
    CssPropertyInfo {
        name: "grid",
        syntax: "<grid-template> | <grid-auto-flow> <grid-auto-rows> / <grid-auto-columns>",
        description: "Shorthand for setting all explicit and implicit grid properties.",
        values: &["none"],
    },
    CssPropertyInfo {
        name: "grid-area",
        syntax: "<grid-line> / <grid-line> / <grid-line> / <grid-line>",
        description: "Shorthand for grid-row-start, grid-column-start, grid-row-end and grid-column-end.",
        values: &["auto"],
    },
    CssPropertyInfo {
        name: "grid-auto-columns",
        syntax: "<track-size>",
        description: "Sets the size of implicitly created grid columns.",
        values: &["auto", "max-content", "min-content"],
    },
    CssPropertyInfo {
        name: "grid-auto-flow",
        syntax: "row | column | dense | row dense | column dense",
        description: "Controls how auto-placed grid items flow into the grid.",
        values: &["column", "column dense", "dense", "row", "row dense"],
    },
    CssPropertyInfo {
        name: "grid-auto-rows",
        syntax: "<track-size>",
        description: "Sets the size of implicitly created grid rows.",
        values: &["auto", "max-content", "min-content"],
    },
    CssPropertyInfo {
        name: "grid-column",
        syntax: "<grid-line> / <grid-line>",
        description: "Shorthand for grid-column-start and grid-column-end.",
        values: &["auto"],
    },
    CssPropertyInfo {
        name: "grid-column-end",
        syntax: "auto | <grid-line>",
        description: "Sets the end line of a grid item's column span.",
        values: &["auto", "span"],
    },
    CssPropertyInfo {
        name: "grid-column-gap",
        syntax: "<length-percentage> | normal",
        description: "Sets the gutter between grid columns.",
        values: &["normal"],
    },
    CssPropertyInfo {
        name: "grid-column-start",
        syntax: "auto | <grid-line>",
        description: "Sets the start line of a grid item's column span.",
        values: &["auto", "span"],
    },
    CssPropertyInfo {
        name: "grid-gap",
        syntax: "<row-gap> <column-gap>",
        description: "Legacy alias for the gap property in grid layouts.",
        values: &["normal"],
    },
    CssPropertyInfo {
        name: "grid-row",
        syntax: "<grid-line> / <grid-line>",
        description: "Shorthand for grid-row-start and grid-row-end.",
        values: &["auto"],
    },
    CssPropertyInfo {
        name: "grid-row-end",
        syntax: "auto | <grid-line>",
        description: "Sets the end line of a grid item's row span.",
        values: &["auto", "span"],
    },
    CssPropertyInfo {
        name: "grid-row-gap",
        syntax: "<length-percentage> | normal",
        description: "Sets the gutter between grid rows.",
        values: &["normal"],
    },
    CssPropertyInfo {
        name: "grid-row-start",
        syntax: "auto | <grid-line>",
        description: "Sets the start line of a grid item's row span.",
        values: &["auto", "span"],
    },
    CssPropertyInfo {
        name: "grid-template",
        syntax: "none | <grid-template-rows> / <grid-template-columns> | <grid-template-areas>",
        description: "Shorthand for grid-template-rows, grid-template-columns and grid-template-areas.",
        values: &["none"],
    },
    CssPropertyInfo {
        name: "grid-template-areas",
        syntax: "none | <string>",
        description: "Defines named grid areas using a visual grid of strings.",
        values: &["none"],
    },
    CssPropertyInfo {
        name: "grid-template-columns",
        syntax: "none | <track-list> | subgrid",
        description: "Defines the column tracks of a grid container.",
        values: &[
            "auto",
            "max-content",
            "min-content",
            "none",
            "repeat",
            "subgrid",
        ],
    },
    CssPropertyInfo {
        name: "grid-template-rows",
        syntax: "none | <track-list> | subgrid",
        description: "Defines the row tracks of a grid container.",
        values: &[
            "auto",
            "max-content",
            "min-content",
            "none",
            "repeat",
            "subgrid",
        ],
    },
    CssPropertyInfo {
        name: "height",
        syntax: "auto | <length-percentage> | min-content | max-content | fit-content",
        description: "Sets the height of the element's content box.",
        values: &["auto", "fit-content", "max-content", "min-content"],
    },
    CssPropertyInfo {
        name: "hyphens",
        syntax: "none | manual | auto",
        description: "Controls whether words are hyphenated automatically at line breaks.",
        values: &["auto", "manual", "none"],
    },
    CssPropertyInfo {
        name: "image-rendering",
        syntax: "auto | crisp-edges | pixelated",
        description: "Sets the scaling algorithm used when rendering images.",
        values: &["auto", "crisp-edges", "pixelated"],
    },
    CssPropertyInfo {
        name: "inline-size",
        syntax: "auto | <length-percentage>",
        description: "Sets the width or height of the element in the inline direction.",
        values: &["auto", "fit-content", "max-content", "min-content"],
    },
    CssPropertyInfo {
        name: "inset",
        syntax: "auto | <length-percentage>",
        description: "Shorthand for top, right, bottom and left.",
        values: &["auto"],
    },
    CssPropertyInfo {
        name: "inset-block",
        syntax: "<length-percentage> | auto",
        description: "Shorthand for inset-block-start and inset-block-end.",
        values: &["auto"],
    },
    CssPropertyInfo {
        name: "inset-block-end",
        syntax: "auto | <length-percentage>",
        description: "Sets the logical block-end inset of the element.",
        values: &["auto"],
    },
    CssPropertyInfo {
        name: "inset-block-start",
        syntax: "auto | <length-percentage>",
        description: "Sets the logical block-start inset of the element.",
        values: &["auto"],
    },
    CssPropertyInfo {
        name: "inset-inline",
        syntax: "<length-percentage> | auto",
        description: "Shorthand for inset-inline-start and inset-inline-end.",
        values: &["auto"],
    },
    CssPropertyInfo {
        name: "inset-inline-end",
        syntax: "auto | <length-percentage>",
        description: "Sets the logical inline-end inset of the element.",
        values: &["auto"],
    },
    CssPropertyInfo {
        name: "inset-inline-start",
        syntax: "auto | <length-percentage>",
        description: "Sets the logical inline-start inset of the element.",
        values: &["auto"],
    },
    CssPropertyInfo {
        name: "isolation",
        syntax: "auto | isolate",
        description: "Sets whether the element creates a new stacking context.",
        values: &["auto", "isolate"],
    },
    CssPropertyInfo {
        name: "justify-content",
        syntax: "normal | start | end | center | flex-start | flex-end | space-between | space-around | space-evenly | stretch",
        description: "Aligns flex items or grid tracks along the main axis.",
        values: &[
            "center",
            "end",
            "flex-end",
            "flex-start",
            "normal",
            "space-around",
            "space-between",
            "space-evenly",
            "start",
            "stretch",
        ],
    },
    CssPropertyInfo {
        name: "justify-items",
        syntax: "normal | stretch | start | end | center | baseline",
        description: "Aligns grid items inside their inline-axis cell.",
        values: &["baseline", "center", "end", "normal", "start", "stretch"],
    },
    CssPropertyInfo {
        name: "justify-self",
        syntax: "auto | normal | stretch | start | end | center | baseline",
        description: "Overrides the inline-axis alignment of a single grid item.",
        values: &[
            "auto", "baseline", "center", "end", "normal", "start", "stretch",
        ],
    },
    CssPropertyInfo {
        name: "left",
        syntax: "auto | <length-percentage>",
        description: "Sets the distance between the left edge of the box and its containing block.",
        values: &["auto"],
    },
    CssPropertyInfo {
        name: "letter-spacing",
        syntax: "normal | <length>",
        description: "Sets the horizontal spacing between characters in text.",
        values: &["normal"],
    },
    CssPropertyInfo {
        name: "line-break",
        syntax: "auto | loose | normal | strict | anywhere",
        description: "Sets how line breaks are handled for CJK text.",
        values: &["anywhere", "auto", "loose", "normal", "strict"],
    },
    CssPropertyInfo {
        name: "line-clamp",
        syntax: "none | <integer>",
        description: "Limits the number of lines shown before truncating block content.",
        values: &["none"],
    },
    CssPropertyInfo {
        name: "line-height",
        syntax: "normal | <number> | <length-percentage>",
        description: "Sets the height of a line box in text.",
        values: &["normal"],
    },
    CssPropertyInfo {
        name: "list-style",
        syntax: "<list-style-type> <list-style-position> <list-style-image>",
        description: "Shorthand for setting list marker properties.",
        values: &["none"],
    },
    CssPropertyInfo {
        name: "list-style-image",
        syntax: "none | <image>",
        description: "Sets an image used as the list item marker.",
        values: &["none"],
    },
    CssPropertyInfo {
        name: "list-style-position",
        syntax: "inside | outside",
        description: "Sets whether the list marker sits inside or outside the principal box.",
        values: &["inside", "outside"],
    },
    CssPropertyInfo {
        name: "list-style-type",
        syntax: "disc | circle | square | decimal | decimal-leading-zero | lower-alpha | upper-alpha | lower-roman | upper-roman | none",
        description: "Sets the marker style for list items.",
        values: &[
            "circle",
            "decimal",
            "decimal-leading-zero",
            "disc",
            "lower-alpha",
            "lower-greek",
            "lower-latin",
            "lower-roman",
            "none",
            "square",
            "upper-alpha",
            "upper-latin",
            "upper-roman",
        ],
    },
    CssPropertyInfo {
        name: "margin",
        syntax: "<length-percentage> | auto",
        description: "Shorthand for setting the margin on all four sides.",
        values: &["auto"],
    },
    CssPropertyInfo {
        name: "margin-block",
        syntax: "<length-percentage> | auto",
        description: "Shorthand for margin-block-start and margin-block-end.",
        values: &["auto"],
    },
    CssPropertyInfo {
        name: "margin-block-end",
        syntax: "<length-percentage> | auto",
        description: "Sets the logical block-end margin of the element.",
        values: &["auto"],
    },
    CssPropertyInfo {
        name: "margin-block-start",
        syntax: "<length-percentage> | auto",
        description: "Sets the logical block-start margin of the element.",
        values: &["auto"],
    },
    CssPropertyInfo {
        name: "margin-bottom",
        syntax: "<length-percentage> | auto",
        description: "Sets the bottom margin of the element.",
        values: &["auto"],
    },
    CssPropertyInfo {
        name: "margin-inline",
        syntax: "<length-percentage> | auto",
        description: "Shorthand for margin-inline-start and margin-inline-end.",
        values: &["auto"],
    },
    CssPropertyInfo {
        name: "margin-inline-end",
        syntax: "<length-percentage> | auto",
        description: "Sets the logical inline-end margin of the element.",
        values: &["auto"],
    },
    CssPropertyInfo {
        name: "margin-inline-start",
        syntax: "<length-percentage> | auto",
        description: "Sets the logical inline-start margin of the element.",
        values: &["auto"],
    },
    CssPropertyInfo {
        name: "margin-left",
        syntax: "<length-percentage> | auto",
        description: "Sets the left margin of the element.",
        values: &["auto"],
    },
    CssPropertyInfo {
        name: "margin-right",
        syntax: "<length-percentage> | auto",
        description: "Sets the right margin of the element.",
        values: &["auto"],
    },
    CssPropertyInfo {
        name: "margin-top",
        syntax: "<length-percentage> | auto",
        description: "Sets the top margin of the element.",
        values: &["auto"],
    },
    CssPropertyInfo {
        name: "mask",
        syntax: "<mask-layer>",
        description: "Shorthand for setting all mask properties.",
        values: &["none"],
    },
    CssPropertyInfo {
        name: "mask-image",
        syntax: "none | <image> | <mask-source>",
        description: "Sets the image used as a mask layer for the element.",
        values: &["none"],
    },
    CssPropertyInfo {
        name: "mask-position",
        syntax: "<position>",
        description: "Sets the position of each mask layer image.",
        values: &["bottom", "center", "left", "right", "top"],
    },
    CssPropertyInfo {
        name: "mask-repeat",
        syntax: "repeat | no-repeat | space | round",
        description: "Sets how mask images repeat within their mask layer.",
        values: &["no-repeat", "repeat", "round", "space"],
    },
    CssPropertyInfo {
        name: "mask-size",
        syntax: "auto | cover | contain | <length-percentage>",
        description: "Sets the size of mask layer images.",
        values: &["auto", "contain", "cover"],
    },
    CssPropertyInfo {
        name: "max-block-size",
        syntax: "none | <length-percentage>",
        description: "Sets the maximum size in the block direction.",
        values: &["none"],
    },
    CssPropertyInfo {
        name: "max-height",
        syntax: "none | <length-percentage> | min-content | max-content | fit-content",
        description: "Sets the maximum height of the element.",
        values: &["fit-content", "max-content", "min-content", "none"],
    },
    CssPropertyInfo {
        name: "max-inline-size",
        syntax: "none | <length-percentage>",
        description: "Sets the maximum size in the inline direction.",
        values: &["none"],
    },
    CssPropertyInfo {
        name: "max-width",
        syntax: "none | <length-percentage> | min-content | max-content | fit-content",
        description: "Sets the maximum width of the element.",
        values: &["fit-content", "max-content", "min-content", "none"],
    },
    CssPropertyInfo {
        name: "min-block-size",
        syntax: "auto | <length-percentage>",
        description: "Sets the minimum size in the block direction.",
        values: &["auto"],
    },
    CssPropertyInfo {
        name: "min-height",
        syntax: "auto | <length-percentage> | min-content | max-content | fit-content",
        description: "Sets the minimum height of the element.",
        values: &["auto", "fit-content", "max-content", "min-content"],
    },
    CssPropertyInfo {
        name: "min-inline-size",
        syntax: "auto | <length-percentage>",
        description: "Sets the minimum size in the inline direction.",
        values: &["auto"],
    },
    CssPropertyInfo {
        name: "min-width",
        syntax: "auto | <length-percentage> | min-content | max-content | fit-content",
        description: "Sets the minimum width of the element.",
        values: &["auto", "fit-content", "max-content", "min-content"],
    },
    CssPropertyInfo {
        name: "mix-blend-mode",
        syntax: "normal | multiply | screen | overlay | darken | lighten | color-dodge | color-burn | hard-light | soft-light | difference | exclusion | hue | saturation | color | luminosity",
        description: "Sets how an element blends with its backdrop and siblings.",
        values: &[
            "color",
            "color-burn",
            "color-dodge",
            "darken",
            "difference",
            "exclusion",
            "hard-light",
            "hue",
            "lighten",
            "luminosity",
            "multiply",
            "normal",
            "overlay",
            "saturate",
            "screen",
            "soft-light",
        ],
    },
    CssPropertyInfo {
        name: "object-fit",
        syntax: "fill | contain | cover | none | scale-down",
        description: "Sets how replaced content such as an image fits inside its box.",
        values: &["contain", "cover", "fill", "none", "scale-down"],
    },
    CssPropertyInfo {
        name: "object-position",
        syntax: "left | right | top | bottom | center | <length-percentage>",
        description: "Sets the alignment of replaced content inside its box.",
        values: &["bottom", "center", "left", "right", "top"],
    },
    CssPropertyInfo {
        name: "offset",
        syntax: "<offset-position> <offset-path> <offset-distance> <offset-rotate>",
        description: "Shorthand for motion-path offset properties.",
        values: &["auto", "none"],
    },
    CssPropertyInfo {
        name: "opacity",
        syntax: "<number> | <percentage>",
        description: "Sets the opacity of the element, where 0 is transparent and 1 is opaque.",
        values: &["0", "0.5", "1"],
    },
    CssPropertyInfo {
        name: "order",
        syntax: "<integer>",
        description: "Sets the order in which flex or grid items are laid out.",
        values: &["-1", "0", "1"],
    },
    CssPropertyInfo {
        name: "outline",
        syntax: "<line-width> <line-style> <color>",
        description: "Shorthand for setting the outline drawn around the element.",
        values: &["none"],
    },
    CssPropertyInfo {
        name: "outline-color",
        syntax: "<color> | invert",
        description: "Sets the color of the outline.",
        values: &["currentcolor", "invert"],
    },
    CssPropertyInfo {
        name: "outline-offset",
        syntax: "<length>",
        description: "Sets the space between the outline and the border edge.",
        values: &["0"],
    },
    CssPropertyInfo {
        name: "outline-style",
        syntax: "auto | none | dotted | dashed | solid | double | groove | ridge | inset | outset",
        description: "Sets the line style of the outline.",
        values: &[
            "auto", "dashed", "dotted", "double", "groove", "inset", "none", "outset", "ridge",
            "solid",
        ],
    },
    CssPropertyInfo {
        name: "outline-width",
        syntax: "<line-width>",
        description: "Sets the width of the outline.",
        values: &["medium", "thick", "thin"],
    },
    CssPropertyInfo {
        name: "overflow",
        syntax: "visible | hidden | clip | scroll | auto",
        description: "Sets how content that overflows the box is handled on both axes.",
        values: &["auto", "clip", "hidden", "scroll", "visible"],
    },
    CssPropertyInfo {
        name: "overflow-anchor",
        syntax: "auto | none",
        description: "Controls whether the browser adjusts scroll position to prevent content jumps.",
        values: &["auto", "none"],
    },
    CssPropertyInfo {
        name: "overflow-wrap",
        syntax: "normal | anywhere | break-word",
        description: "Controls whether long words can break to prevent overflowing their container.",
        values: &["anywhere", "break-word", "normal"],
    },
    CssPropertyInfo {
        name: "overflow-x",
        syntax: "visible | hidden | clip | scroll | auto",
        description: "Sets how content that overflows the box horizontally is handled.",
        values: &["auto", "clip", "hidden", "scroll", "visible"],
    },
    CssPropertyInfo {
        name: "overflow-y",
        syntax: "visible | hidden | clip | scroll | auto",
        description: "Sets how content that overflows the box vertically is handled.",
        values: &["auto", "clip", "hidden", "scroll", "visible"],
    },
    CssPropertyInfo {
        name: "overscroll-behavior",
        syntax: "auto | contain | none",
        description: "Sets what happens when reaching the boundary of a scroll container.",
        values: &["auto", "contain", "none"],
    },
    CssPropertyInfo {
        name: "overscroll-behavior-x",
        syntax: "auto | contain | none",
        description: "Sets horizontal overscroll behavior for a scroll container.",
        values: &["auto", "contain", "none"],
    },
    CssPropertyInfo {
        name: "overscroll-behavior-y",
        syntax: "auto | contain | none",
        description: "Sets vertical overscroll behavior for a scroll container.",
        values: &["auto", "contain", "none"],
    },
    CssPropertyInfo {
        name: "padding",
        syntax: "<length-percentage>",
        description: "Shorthand for setting the padding on all four sides.",
        values: &["0"],
    },
    CssPropertyInfo {
        name: "padding-block",
        syntax: "<length-percentage>",
        description: "Shorthand for padding-block-start and padding-block-end.",
        values: &["0"],
    },
    CssPropertyInfo {
        name: "padding-block-end",
        syntax: "<length-percentage>",
        description: "Sets the logical block-end padding of the element.",
        values: &["0"],
    },
    CssPropertyInfo {
        name: "padding-block-start",
        syntax: "<length-percentage>",
        description: "Sets the logical block-start padding of the element.",
        values: &["0"],
    },
    CssPropertyInfo {
        name: "padding-bottom",
        syntax: "<length-percentage>",
        description: "Sets the bottom padding of the element.",
        values: &["0"],
    },
    CssPropertyInfo {
        name: "padding-inline",
        syntax: "<length-percentage>",
        description: "Shorthand for padding-inline-start and padding-inline-end.",
        values: &["0"],
    },
    CssPropertyInfo {
        name: "padding-inline-end",
        syntax: "<length-percentage>",
        description: "Sets the logical inline-end padding of the element.",
        values: &["0"],
    },
    CssPropertyInfo {
        name: "padding-inline-start",
        syntax: "<length-percentage>",
        description: "Sets the logical inline-start padding of the element.",
        values: &["0"],
    },
    CssPropertyInfo {
        name: "padding-left",
        syntax: "<length-percentage>",
        description: "Sets the left padding of the element.",
        values: &["0"],
    },
    CssPropertyInfo {
        name: "padding-right",
        syntax: "<length-percentage>",
        description: "Sets the right padding of the element.",
        values: &["0"],
    },
    CssPropertyInfo {
        name: "padding-top",
        syntax: "<length-percentage>",
        description: "Sets the top padding of the element.",
        values: &["0"],
    },
    CssPropertyInfo {
        name: "page-break-after",
        syntax: "auto | always | avoid | left | right",
        description: "Sets legacy page break behavior after the element.",
        values: &["always", "auto", "avoid", "left", "right"],
    },
    CssPropertyInfo {
        name: "page-break-before",
        syntax: "auto | always | avoid | left | right",
        description: "Sets legacy page break behavior before the element.",
        values: &["always", "auto", "avoid", "left", "right"],
    },
    CssPropertyInfo {
        name: "page-break-inside",
        syntax: "auto | avoid",
        description: "Sets legacy page break behavior inside the element.",
        values: &["auto", "avoid"],
    },
    CssPropertyInfo {
        name: "paint-order",
        syntax: "normal | fill | stroke | markers",
        description: "Sets the order in which SVG fill, stroke and markers are painted.",
        values: &["fill", "markers", "normal", "stroke"],
    },
    CssPropertyInfo {
        name: "perspective",
        syntax: "none | <length>",
        description: "Sets the distance from the viewer to the z=0 plane for 3D transforms.",
        values: &["none"],
    },
    CssPropertyInfo {
        name: "perspective-origin",
        syntax: "left | right | top | bottom | center | <length-percentage>",
        description: "Sets the position of the viewer looking at a 3D-transformed element.",
        values: &["bottom", "center", "left", "right", "top"],
    },
    CssPropertyInfo {
        name: "place-content",
        syntax: "<align-content> / <justify-content>",
        description: "Shorthand for align-content and justify-content.",
        values: &[
            "center",
            "end",
            "space-around",
            "space-between",
            "space-evenly",
            "start",
            "stretch",
        ],
    },
    CssPropertyInfo {
        name: "place-items",
        syntax: "<align-items> / <justify-items>",
        description: "Shorthand for align-items and justify-items.",
        values: &["baseline", "center", "end", "start", "stretch"],
    },
    CssPropertyInfo {
        name: "place-self",
        syntax: "<align-self> / <justify-self>",
        description: "Shorthand for align-self and justify-self.",
        values: &["auto", "center", "end", "start", "stretch"],
    },
    CssPropertyInfo {
        name: "pointer-events",
        syntax: "auto | none | visiblePainted | visibleFill | visibleStroke | visible | painted | fill | stroke | all",
        description: "Controls whether the element receives pointer events.",
        values: &[
            "all",
            "auto",
            "fill",
            "none",
            "painted",
            "stroke",
            "visible",
            "visibleFill",
            "visiblePainted",
            "visibleStroke",
        ],
    },
    CssPropertyInfo {
        name: "position",
        syntax: "static | relative | absolute | fixed | sticky",
        description: "Sets how the element is positioned in the document.",
        values: &["absolute", "fixed", "relative", "static", "sticky"],
    },
    CssPropertyInfo {
        name: "quotes",
        syntax: "none | auto | <string>",
        description: "Sets the quotation marks used for the open-quote and close-quote keywords.",
        values: &["auto", "none"],
    },
    CssPropertyInfo {
        name: "resize",
        syntax: "none | both | horizontal | vertical | block | inline",
        description: "Sets whether the element can be resized by the user and along which axis.",
        values: &["block", "both", "horizontal", "inline", "none", "vertical"],
    },
    CssPropertyInfo {
        name: "right",
        syntax: "auto | <length-percentage>",
        description: "Sets the distance between the right edge of the box and its containing block.",
        values: &["auto"],
    },
    CssPropertyInfo {
        name: "rotate",
        syntax: "none | <angle> | <axis> <angle>",
        description: "Rotates the element around a transform origin without changing transform.",
        values: &["none"],
    },
    CssPropertyInfo {
        name: "row-gap",
        syntax: "normal | <length-percentage>",
        description: "Sets the gap between rows in grid, flex and multi-column layouts.",
        values: &["normal"],
    },
    CssPropertyInfo {
        name: "scale",
        syntax: "none | <number> | <percentage>",
        description: "Scales the element without changing the transform property.",
        values: &["none"],
    },
    CssPropertyInfo {
        name: "scroll-behavior",
        syntax: "auto | smooth",
        description: "Sets whether scrolling triggered by navigation is smooth or instant.",
        values: &["auto", "smooth"],
    },
    CssPropertyInfo {
        name: "scroll-margin",
        syntax: "<length>",
        description: "Sets the margin used when snapping the element into view.",
        values: &["0"],
    },
    CssPropertyInfo {
        name: "scroll-margin-top",
        syntax: "<length>",
        description: "Sets the top scroll margin used when snapping the element into view.",
        values: &["0"],
    },
    CssPropertyInfo {
        name: "scroll-padding",
        syntax: "auto | <length-percentage>",
        description: "Sets the optimal viewing region used as the scrollport for scroll snapping.",
        values: &["auto"],
    },
    CssPropertyInfo {
        name: "scroll-padding-top",
        syntax: "auto | <length-percentage>",
        description: "Sets the top edge of the optimal viewing region for scroll snapping.",
        values: &["auto"],
    },
    CssPropertyInfo {
        name: "scroll-snap-align",
        syntax: "none | start | end | center",
        description: "Sets the alignment of the element's snap area within the scrollport.",
        values: &["center", "end", "none", "start"],
    },
    CssPropertyInfo {
        name: "scroll-snap-stop",
        syntax: "normal | always",
        description: "Sets whether the scroll container must stop at this snap position.",
        values: &["always", "normal"],
    },
    CssPropertyInfo {
        name: "scroll-snap-type",
        syntax: "none | x | y | block | inline | mandatory | proximity",
        description: "Sets how strictly the scroll container snaps to snap positions.",
        values: &[
            "block",
            "inline",
            "mandatory",
            "none",
            "proximity",
            "x",
            "y",
        ],
    },
    CssPropertyInfo {
        name: "scrollbar-color",
        syntax: "auto | <color>",
        description: "Sets the colors of the scrollbar thumb and track.",
        values: &["auto"],
    },
    CssPropertyInfo {
        name: "scrollbar-gutter",
        syntax: "auto | stable | both-edges",
        description: "Reserves space for the scrollbar to prevent layout shifts.",
        values: &["auto", "both-edges", "stable"],
    },
    CssPropertyInfo {
        name: "scrollbar-width",
        syntax: "auto | thin | none",
        description: "Sets the width of the scrollbar on elements that scroll.",
        values: &["auto", "none", "thin"],
    },
    CssPropertyInfo {
        name: "shape-outside",
        syntax: "none | <basic-shape> | <image> | <box>",
        description: "Defines a shape around which adjacent inline content wraps.",
        values: &[
            "border-box",
            "circle",
            "content-box",
            "ellipse",
            "inset",
            "margin-box",
            "none",
            "padding-box",
            "polygon",
        ],
    },
    CssPropertyInfo {
        name: "stroke",
        syntax: "none | <color> | <url>",
        description: "Defines the color or paint server used to paint the outline of SVG shapes.",
        values: &["currentcolor", "none"],
    },
    CssPropertyInfo {
        name: "stroke-dasharray",
        syntax: "none | <dasharray>",
        description: "Defines the pattern of dashes and gaps used to stroke SVG shapes.",
        values: &["none"],
    },
    CssPropertyInfo {
        name: "stroke-dashoffset",
        syntax: "<length-percentage>",
        description: "Sets the distance into the dash pattern where an SVG stroke begins.",
        values: &["0"],
    },
    CssPropertyInfo {
        name: "stroke-linecap",
        syntax: "butt | round | square",
        description: "Sets the shape of the ends of an SVG stroke.",
        values: &["butt", "round", "square"],
    },
    CssPropertyInfo {
        name: "stroke-linejoin",
        syntax: "miter | round | bevel | miter-clip | arcs",
        description: "Sets the shape of the corners where SVG stroke segments meet.",
        values: &["arcs", "bevel", "miter", "miter-clip", "round"],
    },
    CssPropertyInfo {
        name: "stroke-width",
        syntax: "<length-percentage> | <number>",
        description: "Sets the width of the stroke applied to SVG shapes.",
        values: &["1"],
    },
    CssPropertyInfo {
        name: "tab-size",
        syntax: "<number> | <length>",
        description: "Sets the width of a tab character when rendering whitespace.",
        values: &["8"],
    },
    CssPropertyInfo {
        name: "table-layout",
        syntax: "auto | fixed",
        description: "Sets the algorithm used to lay out table cells, rows and columns.",
        values: &["auto", "fixed"],
    },
    CssPropertyInfo {
        name: "text-align",
        syntax: "start | end | left | right | center | justify",
        description: "Sets the horizontal alignment of inline content.",
        values: &["center", "end", "justify", "left", "right", "start"],
    },
    CssPropertyInfo {
        name: "text-align-last",
        syntax: "auto | start | end | left | right | center | justify",
        description: "Sets the alignment of the last line of a block of text.",
        values: &["auto", "center", "end", "justify", "left", "right", "start"],
    },
    CssPropertyInfo {
        name: "text-decoration",
        syntax: "<line> <style> <color> <thickness>",
        description: "Shorthand for setting text decoration lines and their style.",
        values: &["none"],
    },
    CssPropertyInfo {
        name: "text-decoration-color",
        syntax: "<color>",
        description: "Sets the color of the text decoration line.",
        values: &["currentcolor"],
    },
    CssPropertyInfo {
        name: "text-decoration-line",
        syntax: "none | underline | overline | line-through | blink",
        description: "Sets the kind of line drawn through text decorations.",
        values: &["blink", "line-through", "none", "overline", "underline"],
    },
    CssPropertyInfo {
        name: "text-decoration-style",
        syntax: "solid | double | dotted | dashed | wavy",
        description: "Sets the line style of text decorations.",
        values: &["dashed", "dotted", "double", "solid", "wavy"],
    },
    CssPropertyInfo {
        name: "text-decoration-thickness",
        syntax: "auto | from-font | <length-percentage>",
        description: "Sets the stroke thickness of text decoration lines.",
        values: &["auto", "from-font"],
    },
    CssPropertyInfo {
        name: "text-indent",
        syntax: "<length-percentage> | hanging | each-line",
        description: "Sets the indentation of the first line of a block of text.",
        values: &["0"],
    },
    CssPropertyInfo {
        name: "text-justify",
        syntax: "auto | inter-word | inter-character | none",
        description: "Sets how text is justified when text-align is justify.",
        values: &["auto", "inter-character", "inter-word", "none"],
    },
    CssPropertyInfo {
        name: "text-orientation",
        syntax: "mixed | upright | sideways",
        description: "Sets the orientation of characters in vertical writing modes.",
        values: &["mixed", "sideways", "upright"],
    },
    CssPropertyInfo {
        name: "text-overflow",
        syntax: "clip | ellipsis",
        description: "Sets how hidden overflow content is signaled to the user.",
        values: &["clip", "ellipsis"],
    },
    CssPropertyInfo {
        name: "text-rendering",
        syntax: "auto | optimizeSpeed | optimizeLegibility | geometricPrecision",
        description: "Provides hints to the browser about how to optimize text rendering.",
        values: &[
            "auto",
            "geometricPrecision",
            "optimizeLegibility",
            "optimizeSpeed",
        ],
    },
    CssPropertyInfo {
        name: "text-shadow",
        syntax: "none | <shadow>",
        description: "Attaches one or more shadows to text.",
        values: &["none"],
    },
    CssPropertyInfo {
        name: "text-transform",
        syntax: "none | capitalize | uppercase | lowercase | full-width | full-size-kana",
        description: "Controls capitalization and case transformation of text.",
        values: &[
            "capitalize",
            "full-size-kana",
            "full-width",
            "lowercase",
            "none",
            "uppercase",
        ],
    },
    CssPropertyInfo {
        name: "text-underline-offset",
        syntax: "auto | <length-percentage>",
        description: "Sets the offset of underline text decorations from their default position.",
        values: &["auto"],
    },
    CssPropertyInfo {
        name: "text-wrap",
        syntax: "wrap | nowrap | balance | pretty",
        description: "Controls how text inside an element is wrapped.",
        values: &["balance", "nowrap", "pretty", "wrap"],
    },
    CssPropertyInfo {
        name: "top",
        syntax: "auto | <length-percentage>",
        description: "Sets the distance between the top edge of the box and its containing block.",
        values: &["auto"],
    },
    CssPropertyInfo {
        name: "touch-action",
        syntax: "auto | none | pan-x | pan-y | pan-left | pan-right | pan-up | pan-down | manipulation | pinch-zoom",
        description: "Sets how an element can be manipulated by touch gestures.",
        values: &[
            "auto",
            "manipulation",
            "none",
            "pan-down",
            "pan-left",
            "pan-right",
            "pan-up",
            "pan-x",
            "pan-y",
            "pinch-zoom",
        ],
    },
    CssPropertyInfo {
        name: "transform",
        syntax: "none | <transform-list>",
        description: "Applies two- or three-dimensional transforms to the element.",
        values: &[
            "matrix",
            "matrix3d",
            "none",
            "perspective",
            "rotate",
            "rotate3d",
            "rotateX",
            "rotateY",
            "rotateZ",
            "scale",
            "scale3d",
            "scaleX",
            "scaleY",
            "scaleZ",
            "skew",
            "skewX",
            "skewY",
            "translate",
            "translate3d",
            "translateX",
            "translateY",
            "translateZ",
        ],
    },
    CssPropertyInfo {
        name: "transform-origin",
        syntax: "left | right | top | bottom | center | <length-percentage>",
        description: "Sets the origin point for transforms applied to the element.",
        values: &["bottom", "center", "left", "right", "top"],
    },
    CssPropertyInfo {
        name: "transform-style",
        syntax: "flat | preserve-3d",
        description: "Sets whether children of the element are positioned in 3D space.",
        values: &["flat", "preserve-3d"],
    },
    CssPropertyInfo {
        name: "transition",
        syntax: "<property> <duration> <timing-function> <delay>",
        description: "Shorthand for setting transition longhand properties.",
        values: &["none"],
    },
    CssPropertyInfo {
        name: "transition-delay",
        syntax: "<time>",
        description: "Sets the delay before a transition starts.",
        values: &["0s"],
    },
    CssPropertyInfo {
        name: "transition-duration",
        syntax: "<time>",
        description: "Sets how long a transition takes to complete.",
        values: &["0s"],
    },
    CssPropertyInfo {
        name: "transition-property",
        syntax: "none | all | <custom-ident>",
        description: "Sets the properties that transitions should animate.",
        values: &["all", "none"],
    },
    CssPropertyInfo {
        name: "transition-timing-function",
        syntax: "ease | linear | ease-in | ease-out | ease-in-out | step-start | step-end | <cubic-bezier()> | <steps()>",
        description: "Describes how a transition progresses over its duration.",
        values: &[
            "cubic-bezier",
            "ease",
            "ease-in",
            "ease-in-out",
            "ease-out",
            "linear",
            "step-end",
            "step-start",
            "steps",
        ],
    },
    CssPropertyInfo {
        name: "translate",
        syntax: "none | <length-percentage>",
        description: "Translates the element without changing the transform property.",
        values: &["none"],
    },
    CssPropertyInfo {
        name: "unicode-bidi",
        syntax: "normal | embed | isolate | bidi-override | isolate-override | plaintext",
        description: "Controls how bidirectional text is combined with the direction property.",
        values: &[
            "bidi-override",
            "embed",
            "isolate",
            "isolate-override",
            "normal",
            "plaintext",
        ],
    },
    CssPropertyInfo {
        name: "user-select",
        syntax: "auto | text | none | contain | all",
        description: "Controls whether users can select text in the element.",
        values: &["all", "auto", "contain", "none", "text"],
    },
    CssPropertyInfo {
        name: "vertical-align",
        syntax: "baseline | sub | super | text-top | text-bottom | middle | top | bottom | <length-percentage>",
        description: "Sets the vertical alignment of inline or table-cell boxes.",
        values: &[
            "baseline",
            "bottom",
            "middle",
            "sub",
            "super",
            "text-bottom",
            "text-top",
            "top",
        ],
    },
    CssPropertyInfo {
        name: "visibility",
        syntax: "visible | hidden | collapse",
        description: "Sets whether the element is visible without changing layout.",
        values: &["collapse", "hidden", "visible"],
    },
    CssPropertyInfo {
        name: "white-space",
        syntax: "normal | nowrap | pre | pre-wrap | pre-line | break-spaces",
        description: "Sets how whitespace and line breaks inside the element are handled.",
        values: &[
            "break-spaces",
            "normal",
            "nowrap",
            "pre",
            "pre-line",
            "pre-wrap",
        ],
    },
    CssPropertyInfo {
        name: "width",
        syntax: "auto | <length-percentage> | min-content | max-content | fit-content",
        description: "Sets the width of the element's content box.",
        values: &["auto", "fit-content", "max-content", "min-content"],
    },
    CssPropertyInfo {
        name: "will-change",
        syntax: "auto | scroll-position | contents | <custom-ident>",
        description: "Hints to the browser which properties are expected to change.",
        values: &["auto", "contents", "scroll-position"],
    },
    CssPropertyInfo {
        name: "word-break",
        syntax: "normal | break-all | keep-all | break-word",
        description: "Sets whether line breaks may occur within words.",
        values: &["break-all", "break-word", "keep-all", "normal"],
    },
    CssPropertyInfo {
        name: "word-spacing",
        syntax: "normal | <length-percentage>",
        description: "Sets the spacing between words in text.",
        values: &["normal"],
    },
    CssPropertyInfo {
        name: "word-wrap",
        syntax: "normal | break-word | anywhere",
        description: "Legacy alias for overflow-wrap.",
        values: &["anywhere", "break-word", "normal"],
    },
    CssPropertyInfo {
        name: "writing-mode",
        syntax: "horizontal-tb | vertical-rl | vertical-lr | sideways-rl | sideways-lr",
        description: "Sets whether text lines are laid out horizontally or vertically.",
        values: &[
            "horizontal-tb",
            "sideways-lr",
            "sideways-rl",
            "vertical-lr",
            "vertical-rl",
        ],
    },
    CssPropertyInfo {
        name: "z-index",
        syntax: "auto | <integer>",
        description: "Sets the stack order of a positioned element.",
        values: &["auto"],
    },
    CssPropertyInfo {
        name: "zoom",
        syntax: "normal | reset | <percentage> | <number>",
        description: "Scales the element and its layout using the zoom rendering model.",
        values: &["normal", "reset"],
    },
];

/// Sorted table of CSS pseudo-classes.
pub static CSS_PSEUDO_CLASSES: &[CssPseudoInfo] = &[
    CssPseudoInfo {
        name: "active",
        description: "Matches when the element is being activated by the user, such as during a mouse press.",
    },
    CssPseudoInfo {
        name: "any-link",
        description: "Matches any hyperlink element that has an href attribute.",
    },
    CssPseudoInfo {
        name: "autofill",
        description: "Matches when an input element is autofilled by the browser.",
    },
    CssPseudoInfo {
        name: "checked",
        description: "Matches checked radio buttons, checkboxes or selected option elements.",
    },
    CssPseudoInfo {
        name: "closed",
        description: "Matches a dialog or popover element that is in the closed state.",
    },
    CssPseudoInfo {
        name: "default",
        description: "Matches form elements that are the default among a group of similar elements.",
    },
    CssPseudoInfo {
        name: "defined",
        description: "Matches custom elements that have been defined and upgraded.",
    },
    CssPseudoInfo {
        name: "disabled",
        description: "Matches disabled user interface elements.",
    },
    CssPseudoInfo {
        name: "empty",
        description: "Matches elements that have no children or text content.",
    },
    CssPseudoInfo {
        name: "enabled",
        description: "Matches enabled user interface elements.",
    },
    CssPseudoInfo {
        name: "first",
        description: "Matches the first page of a paged media document.",
    },
    CssPseudoInfo {
        name: "first-child",
        description: "Matches an element that is the first child of its parent.",
    },
    CssPseudoInfo {
        name: "first-of-type",
        description: "Matches the first sibling of its type.",
    },
    CssPseudoInfo {
        name: "focus",
        description: "Matches an element that currently has keyboard focus.",
    },
    CssPseudoInfo {
        name: "focus-visible",
        description: "Matches an element that should visibly show focus.",
    },
    CssPseudoInfo {
        name: "focus-within",
        description: "Matches an element if it or any descendant has focus.",
    },
    CssPseudoInfo {
        name: "fullscreen",
        description: "Matches an element that is currently displayed in fullscreen mode.",
    },
    CssPseudoInfo {
        name: "has",
        description: "Matches an element that has a descendant matching the selector argument.",
    },
    CssPseudoInfo {
        name: "host",
        description: "Matches the shadow host of a shadow tree.",
    },
    CssPseudoInfo {
        name: "hover",
        description: "Matches when the user designates an element with a pointing device.",
    },
    CssPseudoInfo {
        name: "in-range",
        description: "Matches an input whose value is within its allowed range.",
    },
    CssPseudoInfo {
        name: "indeterminate",
        description: "Matches input elements whose state is indeterminate.",
    },
    CssPseudoInfo {
        name: "invalid",
        description: "Matches form elements whose contents fail validation.",
    },
    CssPseudoInfo {
        name: "is",
        description: "Matches an element that matches any selector in its argument list.",
    },
    CssPseudoInfo {
        name: "lang",
        description: "Matches an element based on its language setting.",
    },
    CssPseudoInfo {
        name: "last-child",
        description: "Matches an element that is the last child of its parent.",
    },
    CssPseudoInfo {
        name: "last-of-type",
        description: "Matches the last sibling of its type.",
    },
    CssPseudoInfo {
        name: "left",
        description: "Matches left-hand pages of a paged media document.",
    },
    CssPseudoInfo {
        name: "link",
        description: "Matches links that have not yet been visited.",
    },
    CssPseudoInfo {
        name: "modal",
        description: "Matches an element that is in a modal state, such as an open modal dialog.",
    },
    CssPseudoInfo {
        name: "not",
        description: "Matches elements that do not match the selector argument.",
    },
    CssPseudoInfo {
        name: "nth-child",
        description: "Matches an element that is the nth child of its parent.",
    },
    CssPseudoInfo {
        name: "nth-last-child",
        description: "Matches an element that is the nth child counted from the end.",
    },
    CssPseudoInfo {
        name: "nth-last-of-type",
        description: "Matches the nth sibling of its type counted from the end.",
    },
    CssPseudoInfo {
        name: "nth-of-type",
        description: "Matches the nth sibling of its type.",
    },
    CssPseudoInfo {
        name: "only-child",
        description: "Matches an element that is the only child of its parent.",
    },
    CssPseudoInfo {
        name: "only-of-type",
        description: "Matches an element that is the only sibling of its type.",
    },
    CssPseudoInfo {
        name: "open",
        description: "Matches a dialog or details element that is in the open state.",
    },
    CssPseudoInfo {
        name: "optional",
        description: "Matches input elements that are not required.",
    },
    CssPseudoInfo {
        name: "out-of-range",
        description: "Matches an input whose value is outside its allowed range.",
    },
    CssPseudoInfo {
        name: "part",
        description: "Matches a shadow part exposed through the part attribute.",
    },
    CssPseudoInfo {
        name: "placeholder-shown",
        description: "Matches an input showing placeholder text.",
    },
    CssPseudoInfo {
        name: "popover-open",
        description: "Matches a popover element that is currently open.",
    },
    CssPseudoInfo {
        name: "read-only",
        description: "Matches elements that are not editable by the user.",
    },
    CssPseudoInfo {
        name: "read-write",
        description: "Matches elements that are editable by the user.",
    },
    CssPseudoInfo {
        name: "required",
        description: "Matches input elements that are required.",
    },
    CssPseudoInfo {
        name: "right",
        description: "Matches right-hand pages of a paged media document.",
    },
    CssPseudoInfo {
        name: "root",
        description: "Matches the root element of the document.",
    },
    CssPseudoInfo {
        name: "scope",
        description: "Matches elements that are a reference point for selector matching.",
    },
    CssPseudoInfo {
        name: "target",
        description: "Matches the element targeted by the document URL fragment.",
    },
    CssPseudoInfo {
        name: "target-within",
        description: "Matches an element that is a target or contains a target.",
    },
    CssPseudoInfo {
        name: "user-invalid",
        description: "Matches an input that is invalid after user interaction.",
    },
    CssPseudoInfo {
        name: "user-valid",
        description: "Matches an input that is valid after user interaction.",
    },
    CssPseudoInfo {
        name: "valid",
        description: "Matches form elements whose contents satisfy validation.",
    },
    CssPseudoInfo {
        name: "visited",
        description: "Matches links that the user has already visited.",
    },
    CssPseudoInfo {
        name: "where",
        description: "Matches any selector in its argument list with zero specificity.",
    },
];

/// Sorted table of CSS pseudo-elements.
pub static CSS_PSEUDO_ELEMENTS: &[CssPseudoInfo] = &[
    CssPseudoInfo {
        name: "after",
        description: "Generates content inserted after the contents of the element.",
    },
    CssPseudoInfo {
        name: "backdrop",
        description: "Represents the viewport backdrop behind a top-layer element.",
    },
    CssPseudoInfo {
        name: "before",
        description: "Generates content inserted before the contents of the element.",
    },
    CssPseudoInfo {
        name: "cue",
        description: "Represents a WebVTT cue box.",
    },
    CssPseudoInfo {
        name: "file-selector-button",
        description: "Represents the button that opens the file picker for an input element.",
    },
    CssPseudoInfo {
        name: "first-letter",
        description: "Selects the first letter of the first line of a block container.",
    },
    CssPseudoInfo {
        name: "first-line",
        description: "Selects the first line of a block container.",
    },
    CssPseudoInfo {
        name: "grammar-error",
        description: "Represents text flagged by the browser as grammatically incorrect.",
    },
    CssPseudoInfo {
        name: "highlight",
        description: "Represents a highlight area produced by the custom highlight API.",
    },
    CssPseudoInfo {
        name: "marker",
        description: "Represents the automatically generated bullet or number of a list item.",
    },
    CssPseudoInfo {
        name: "part",
        description: "Represents a shadow part exposed for styling by the host.",
    },
    CssPseudoInfo {
        name: "placeholder",
        description: "Represents the placeholder text of an input element.",
    },
    CssPseudoInfo {
        name: "selection",
        description: "Represents the portion of text selected by the user.",
    },
    CssPseudoInfo {
        name: "slotted",
        description: "Represents elements slotted into a shadow tree slot.",
    },
    CssPseudoInfo {
        name: "spelling-error",
        description: "Represents text flagged by the browser as misspelled.",
    },
    CssPseudoInfo {
        name: "target-text",
        description: "Represents the text matched by a text fragment directive.",
    },
    CssPseudoInfo {
        name: "view-transition",
        description: "Represents the root of a view transition pseudo-element tree.",
    },
    CssPseudoInfo {
        name: "view-transition-group",
        description: "Represents a view transition group for a transitioning element.",
    },
    CssPseudoInfo {
        name: "view-transition-image-pair",
        description: "Represents the old and new snapshots of a transitioning element.",
    },
    CssPseudoInfo {
        name: "view-transition-new",
        description: "Represents the new snapshot of a transitioning element.",
    },
    CssPseudoInfo {
        name: "view-transition-old",
        description: "Represents the old snapshot of a transitioning element.",
    },
];

/// Sorted table of CSS at-rules.
pub static CSS_AT_RULES: &[CssAtRuleInfo] = &[
    CssAtRuleInfo {
        name: "charset",
        syntax: "@charset <string>;",
        description: "Declares the character encoding used by the stylesheet.",
    },
    CssAtRuleInfo {
        name: "container",
        syntax: "@container <name> <query> { ... }",
        description: "Applies styles based on the size or style features of a container.",
    },
    CssAtRuleInfo {
        name: "counter-style",
        syntax: "@counter-style <name> { ... }",
        description: "Defines a custom counter style for generated list markers.",
    },
    CssAtRuleInfo {
        name: "document",
        syntax: "@document <url-match> { ... }",
        description: "Applies styles to documents matching a URL condition.",
    },
    CssAtRuleInfo {
        name: "font-face",
        syntax: "@font-face { ... }",
        description: "Defines a custom font to be used in the document.",
    },
    CssAtRuleInfo {
        name: "font-feature-values",
        syntax: "@font-feature-values <family> { ... }",
        description: "Defines named values for font feature settings.",
    },
    CssAtRuleInfo {
        name: "font-palette-values",
        syntax: "@font-palette-values <name> { ... }",
        description: "Defines a custom color palette for a color font.",
    },
    CssAtRuleInfo {
        name: "import",
        syntax: "@import <url> <layer> <supports> <media>;",
        description: "Imports another stylesheet into the current one.",
    },
    CssAtRuleInfo {
        name: "keyframes",
        syntax: "@keyframes <name> { ... }",
        description: "Defines intermediate frames for CSS animations.",
    },
    CssAtRuleInfo {
        name: "layer",
        syntax: "@layer <name> { ... }",
        description: "Declares a cascade layer and its rules.",
    },
    CssAtRuleInfo {
        name: "media",
        syntax: "@media <media-query-list> { ... }",
        description: "Applies styles based on media queries such as width or color scheme.",
    },
    CssAtRuleInfo {
        name: "namespace",
        syntax: "@namespace <prefix> <url>;",
        description: "Declares XML namespaces for selector matching.",
    },
    CssAtRuleInfo {
        name: "page",
        syntax: "@page <page-selector> { ... }",
        description: "Defines styles for printed pages.",
    },
    CssAtRuleInfo {
        name: "position-try",
        syntax: "@position-try <name> { ... }",
        description: "Defines fallback positions for anchored positioned elements.",
    },
    CssAtRuleInfo {
        name: "property",
        syntax: "@property <name> { ... }",
        description: "Defines a registered CSS custom property with a syntax and initial value.",
    },
    CssAtRuleInfo {
        name: "scope",
        syntax: "@scope (<start>) to (<end>) { ... }",
        description: "Applies styles to a scoped subtree of elements.",
    },
    CssAtRuleInfo {
        name: "starting-style",
        syntax: "@starting-style { ... }",
        description: "Defines styles used before an element's first style update.",
    },
    CssAtRuleInfo {
        name: "supports",
        syntax: "@supports <condition> { ... }",
        description: "Applies styles only when the browser supports given features.",
    },
    CssAtRuleInfo {
        name: "view-transition",
        syntax: "@view-transition { ... }",
        description: "Defines styles for view transition pseudo-elements.",
    },
];

/// Look up a CSS property by lowercase name.
pub fn property(name: &str) -> Option<&'static CssPropertyInfo> {
    CSS_PROPERTIES
        .binary_search_by(|info| info.name.cmp(name))
        .ok()
        .map(|index| &CSS_PROPERTIES[index])
}

/// Look up a pseudo-class by lowercase name.
pub fn pseudo_class(name: &str) -> Option<&'static CssPseudoInfo> {
    CSS_PSEUDO_CLASSES
        .binary_search_by(|info| info.name.cmp(name))
        .ok()
        .map(|index| &CSS_PSEUDO_CLASSES[index])
}

/// Look up a pseudo-element by lowercase name.
pub fn pseudo_element(name: &str) -> Option<&'static CssPseudoInfo> {
    CSS_PSEUDO_ELEMENTS
        .binary_search_by(|info| info.name.cmp(name))
        .ok()
        .map(|index| &CSS_PSEUDO_ELEMENTS[index])
}

/// Look up an at-rule by lowercase name (without the leading `@`).
pub fn at_rule(name: &str) -> Option<&'static CssAtRuleInfo> {
    CSS_AT_RULES
        .binary_search_by(|info| info.name.cmp(name))
        .ok()
        .map(|index| &CSS_AT_RULES[index])
}

/// Contiguous slice of properties whose names start with `prefix`.
pub fn properties_with_prefix(prefix: &str) -> &'static [CssPropertyInfo] {
    let start = CSS_PROPERTIES.partition_point(|info| info.name < prefix);
    let rest = &CSS_PROPERTIES[start..];
    let end = rest
        .iter()
        .position(|info| !info.name.starts_with(prefix))
        .unwrap_or(rest.len());
    &rest[..end]
}

/// Description of a CSS-wide global keyword, if known.
pub fn global_value_description(name: &str) -> Option<&'static str> {
    match name {
        "inherit" => Some("Sets the property to the computed value of its parent element."),
        "initial" => {
            Some("Sets the property to its initial value as defined by the CSS specification.")
        }
        "revert" => Some(
            "Reverts the property to the value established by the user or user-agent stylesheet.",
        ),
        "revert-layer" => Some("Reverts the property to its value in the previous cascade layer."),
        "unset" => Some(
            "Resets the property to its inherited value if inherited, otherwise its initial value.",
        ),
        _ => None,
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn tables_are_sorted() {
        assert!(CSS_PROPERTIES.windows(2).all(|w| w[0].name < w[1].name));
        assert!(CSS_PSEUDO_CLASSES.windows(2).all(|w| w[0].name < w[1].name));
        assert!(
            CSS_PSEUDO_ELEMENTS
                .windows(2)
                .all(|w| w[0].name < w[1].name)
        );
        assert!(CSS_AT_RULES.windows(2).all(|w| w[0].name < w[1].name));
    }
}
