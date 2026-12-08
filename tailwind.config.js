/** @type {import('tailwindcss').Config} */
module.exports = {
    content: ["./templates/**/*.{html,js}"],
    theme: {
        colors: {
            primary: {
                DEFAULT: "#a9cefa",
                dark: "#c3dfff",
                darker: "#91b8e8"
            },
            general: "#edf0f5",
            grey: "#939ba9",
            "dark-grey": "#c3cedd",
            "off-white": "#252a32",
            sub: "#a0a8b5",
            night: "#0d1723",
            disabled: "#D9D9D9",
            "light-grey": "#D9D9D9",
            white: "#FFFFFF",
            surface: "#101318",


            success: "#00BA88",
            error: "#f99dae",

            base: "#090b0f",

            transparent: "#00000000",
        },
        fontFamily: {
            sans: [
                '"DM Sans"',
                "-apple-system",
                "BlinkMacSystemFont",
                '"Segoe UI"',
                "sans-serif",
            ],
            mono: ['"IBM Plex Mono"', 'ui-monospace', 'monospace'],
        },
        extend: {
            width: {
                page: "73.75rem",
            },
            fontSize: {
                small: ["1rem", { lineHeight: "1.5rem" }],
                medium: ["1.25rem", { lineHeight: "1.875rem" }],
                large: ["1.5625rem", { lineHeight: "2.34375rem" }],
                "display-medium": ["2.375rem", { lineHeight: "2.375rem" }],
                "display-large": ["3rem", { lineHeight: "3rem" }],
            },
        },
    },
    plugins: [
        require('@tailwindcss/typography'),
    ]
};
