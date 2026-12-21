module.exports = {
  title: "TeslaMate CN",
  tagline: "特友会 · 车辆数据中心",
  url: process.env.DOCS_URL || "http://localhost:3300",
  i18n: { defaultLocale: "zh-Hans", locales: ["zh-Hans"] },
  baseUrl: "/",
  favicon: "img/crest.svg",
  organizationName: "kafuunochino",
  projectName: "teslamate",
  future: {
    v4: true,
  },
  storage: {
    type: "localStorage",
    namespace: true,
  },
  themeConfig: {
    colorMode: { respectPrefersColorScheme: true },
    navbar: {
      title: "特友会 · 使用手册",
      logo: {
        alt: "",
        src: "img/crest.svg",
      },
      items: [
        {
          to: "/docs/cn/guide",
          label: "使用指南",
          position: "left",
        },
        {
          to: "/docs/cn/install",
          label: "安装与升级",
          position: "left",
        },
        {
          to: "/docs/installation/docker",
          label: "上游参考（英文）",
          position: "left",
        },
        {
          href: "https://github.com/kafuunochino/teslamate",
          label: "GitHub",
          position: "right",
        },
      ],
    },
    prism: {
      additionalLanguages: ["apacheconf", "sql"],
    },
  },
  presets: [
    [
      "@docusaurus/preset-classic",
      {
        docs: {
          sidebarCollapsible: true,
          sidebarPath: require.resolve("./sidebars.js"),
          editUrl:
            "https://github.com/kafuunochino/teslamate/edit/main/website/",
        },
        theme: {
          customCss: require.resolve("./src/css/custom.css"),
        },
      },
    ],
  ],
  plugins: [
    [
      "@docusaurus/plugin-client-redirects",
      {
        redirects: [
          {
            from: "/docs/maintenance/backup_restore",
            to: "/docs/maintenance/backup",
          },
        ],
      },
    ],
  ],
};
