import React, { useState } from "react";
import Layout from "@theme/Layout";
import Link from "@docusaurus/Link";
import dashboard from "../../../docs/teyouhui/dashboard.png";
import sleep from "../../../docs/teyouhui/sleep.png";
import analysis from "../../../docs/teyouhui/analysis.png";
import mobile from "../../../docs/teyouhui/mobile-dashboard.png";
import calendar from "../../../docs/teyouhui/mobile-calendar.png";
import charging from "../../../docs/teyouhui/mobile-charging-15.png";
import styles from "./styles.module.css";

const examples = [
  [dashboard, "首页", "查看最近采样时间和近 30 天的用车情况"],
  [sleep, "休眠", "对照停车期间的上线记录和电量变化"],
  [analysis, "分析", "比较两个周期，按出发时段、里程和气温看能耗"],
];

const handsets = [
  [mobile, "首页", "核对车辆状态、最近采样时间和剩余续航"],
  [calendar, "日历", "从年度里程回到某天的行程和账单"],
  [charging, "充电", "查看单次功率曲线和实际支付的费用"],
];

function Screens({ screens, phone }) {
  const [selected, select] = useState(0);
  const [src, label, detail] = screens[selected];

  return (
    <figure className={phone ? styles.phone : styles.desktop}>
      <div role="group" aria-label="切换示例页面" className={styles.switcher}>
        {screens.map(([, title], i) => (
          <button
            key={title}
            type="button"
            aria-pressed={i === selected}
            onClick={() => select(i)}
          >
            {title}
          </button>
        ))}
      </div>
      <a
        href={src}
        aria-label={`打开${label}大图`}
        target="_blank"
        rel="noreferrer"
      >
        <img
          src={src}
          loading="lazy"
          width={phone ? 390 : 1440}
          height={phone ? 844 : 950}
          alt={label + "页面，" + detail}
        />
      </a>
      <figcaption aria-live="polite">演示数据 · {detail}</figcaption>
    </figure>
  );
}

export default function Home() {
  return (
    <Layout
      title="特友会使用指南"
      description="TeslaMate CN 中文指南，查看行程、充电和停车期间的休眠记录，了解统一平台的安装与升级。"
    >
      <main className={styles.body}>
        <section className={styles.hero}>
          <div className={styles.copy}>
            <div className={styles.eyebrow}>
              TESLAMATE CN <span>4.2</span>
            </div>
            <h1>
              从一次出发，
              <br />
              到一年的行程
            </h1>
            <p>
              在自己的服务器上保存车辆数据。回放路线，核对充电账单，查看停车期间的上线记录。
            </p>
            <div className={styles.actions}>
              <Link to="/docs/cn/guide">
                使用指南 <span aria-hidden="true">→</span>
              </Link>
              <Link to="/docs/cn/install">安装与升级</Link>
            </div>
          </div>
          <Screens screens={examples} />
          <Screens screens={handsets} phone />
        </section>
        <nav className={styles.topics} aria-label="常见问题">
          {[
            [
              "sampling",
              "页面刷新了，采样时间为什么没变？",
              "了解实时读数与历史统计的更新频率",
            ],
            [
              "sleep",
              "停车后，车辆为什么经常上线？",
              "检查休眠时间线，按车调整在线确认时间",
            ],
            [
              "cost",
              "怎样核对充电费用？",
              "从月历定位到单次账单，补记实付金额",
            ],
          ].map(([id, title, text]) => (
            <Link key={id} to={`/docs/cn/guide#${id}`}>
              <strong>{title}</strong>
              <span>
                {text} <b aria-hidden="true">↗</b>
              </span>
            </Link>
          ))}
        </nav>
        <footer>
          特友会 · 独立维护的 TeslaMate 衍生项目，与 Tesla 公司无隶属关系。
        </footer>
      </main>
    </Layout>
  );
}
