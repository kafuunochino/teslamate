defmodule TeslaMate.TeslaFleet.Catalog do
  @moduledoc """
  Fleet API operations exposed to the vehicle owner. Paths, methods, scopes
  and allowed argument types are determined here, never by the browser.
  Reference: developer.tesla.com/docs/fleet-api/endpoints/vehicle-commands
  """
  @groups [
    {"vehicle", "车辆状态", "car-info"},
    {"doors", "车门与寻车", "car-door"},
    {"climate", "温控与座椅", "fan"},
    {"power", "充电控制", "ev-station"},
    {"plan", "充电与出发计划", "calendar-clock"},
    {"travel", "导航与媒体", "map-marker-path"},
    {"security", "驾驶与安全", "shield-car"},
    {"family", "家长控制", "account-child"},
    {"software", "软件与设置", "cellphone-arrow-down"},
    {"care", "维保与配置", "car-wrench"},
    {"access", "钥匙与共享", "key-variant"},
    {"bills", "超充与发票", "receipt-text-outline"},
    {"stream", "连接与遥测", "access-point"},
    {"account", "账户与产品", "account-circle-outline"},
    {"energy", "家庭能源", "home-lightning-bolt-outline"},
    {"storage", "储能控制", "home-battery-outline"},
    {"business", "企业与合作伙伴", "domain"}
  ]
  @primary ~w(vehicle_device_data)
  @charging ~w(vehicle_cmds vehicle_charging_cmds)
  @controls ~w(vehicle_cmds)
  @energy ~w(energy_device_data)
  @energy_write ~w(energy_cmds)
  @week ~w(Monday Tuesday Wednesday Thursday Friday Saturday Sunday)
  @sensitive ~w(wake_up door_unlock actuate_trunk window_control sun_roof_control trigger_homelink
    set_sentry_mode remote_start_drive guest_mode erase_user_data set_valet_mode reset_valet_pin
    set_pin_to_drive reset_pin_to_drive_pin clear_pin_to_drive_admin speed_limit_activate
    speed_limit_deactivate speed_limit_clear_pin speed_limit_clear_pin_admin speed_limit_set_limit
    parental_controls_activate parental_controls_deactivate parental_controls_clear_pin_admin
    parental_controls_set_speed_limit parental_controls_enable_setting schedule_software_update
    cancel_software_update share_invites_create share_invites_revoke share_invites_redeem
    drivers_remove fleet_telemetry_delete enterprise_payer request_data_report partner_register
    time_of_use_settings grid_import_export)
  @direct ~w(navigation_request navigation_gps_request navigation_sc_request
    navigation_waypoints_request upcoming_calendar_entries)
  @legacy ~w(remote_auto_steering_wheel_heat_climate_request remote_steering_wheel_heat_level_request
    remote_boombox sun_roof_control)
  @days Enum.zip(@week, ~w(周一 周二 周三 周四 周五 周六 周日))
  @on_off [{true, "开启"}, {false, "关闭"}]
  @front [{1, "前排左侧"}, {2, "前排右侧"}]
  @heaters Enum.with_index(~w(前排左侧 前排右侧 二排左侧 二排左靠背 二排中间 二排右侧 二排右靠背 三排左侧 三排右侧), fn label, n ->
             {n, label}
           end)
  @levels [{0, "关闭"}, {1, "低"}, {2, "中"}, {3, "高"}]

  def groups, do: @groups
  def all, do: commands() ++ resources()
  def fetch(name) when is_binary(name), do: Enum.find(all(), &(&1.id == name))
  def fetch(_), do: nil
  def group(id), do: Enum.find(@groups, &(elem(&1, 0) == id))

  defp field(key, label, kind, attrs \\ []) do
    Map.merge(
      %{
        key: key,
        label: label,
        type: kind,
        min: nil,
        max: nil,
        default: nil,
        required: true,
        options: [],
        placeholder: nil
      },
      Map.new(attrs)
    )
  end

  defp select(key, label, options, default \\ nil),
    do: field(key, label, :select, options: options, default: default)

  defp flag(key, label, default \\ nil), do: select(key, label, @on_off, default)

  defp int(key, label, low, high, default \\ nil),
    do: field(key, label, :integer, min: low, max: high, default: default)

  defp number(key, label, low, high, default \\ nil),
    do: field(key, label, :number, min: low, max: high, default: default)

  defp text(key, label, length), do: field(key, label, :text, max: length)
  defp pin(key \\ "pin"), do: field(key, "车辆四位 PIN 码", :pin, max: 4)
  defp time(key, label), do: field(key, label, :time)
  defp identifier(key, label), do: field(key, label, :identifier, max: 128)
  defp coord, do: [number("lat", "纬度 · WGS84", -90, 90), number("lon", "经度 · WGS84", -180, 180)]

  defp schedule,
    do:
      coord() ++
        [
          field("id", "计划编号（新建留空）", :integer,
            min: 1,
            max: 9_007_199_254_740_991,
            required: false
          ),
          field("days_of_week", "生效日", :days, options: @days),
          flag("one_time", "仅执行一次", false),
          flag("enabled", "启用计划", true)
        ]

  defp date_range, do: [field("start_date", "开始日期", :date), field("end_date", "结束日期", :date)]
  defp site, do: int("energy_site_id", "能源站点 ID", 1, 9_223_372_036_854_775_807)
  defp pagination, do: [int("page", "页码", 1, 10_000, 1), int("per_page", "每页数量", 1, 25, 10)]
  defp speed, do: int("limit_kmh", "限速（公里 / 小时，按整英里换算）", 81, 145, 105)

  defp op(group, id, label, icon, args, opts \\ []) do
    opts = Map.new(opts)

    Map.merge(
      %{
        group: group,
        id: id,
        label: label,
        icon: icon,
        fields: args,
        kind: :read,
        scopes: @primary,
        target: :vehicle,
        sensitive: id in @sensitive,
        help: nil,
        partner: false,
        region: nil,
        online: false,
        route: :api,
        location: false,
        destructive: id == "erase_user_data"
      },
      opts
    )
  end

  defp cmd(group, id, label, icon, args \\ [], help \\ nil) do
    scopes =
      if group == "power" or
           id in ~w(add_charge_schedule add_precondition_schedule remove_charge_schedule remove_precondition_schedule),
         do: @charging,
         else: @controls

    route =
      cond do
        id in @direct -> :api
        id in @legacy -> :legacy
        true -> :proxy
      end

    op(group, id, label, icon, args,
      kind: :command,
      scopes: scopes,
      route: route,
      online: true,
      help: help
    )
  end

  def commands do
    [
      cmd("doors", "door_lock", "锁车", "lock-outline"),
      cmd("doors", "door_unlock", "解锁车辆", "lock-open-variant-outline", [], "车门将解锁，请先确认车辆周围安全。"),
      cmd(
        "doors",
        "actuate_trunk",
        "前后备箱",
        "car-back",
        [select("which_trunk", "位置", [{"front", "前备箱"}, {"rear", "后备箱"}])],
        "请确认开启范围内没有人员或障碍物。前备箱开启后可能需要手动关闭。"
      ),
      cmd(
        "doors",
        "window_control",
        "车窗通风与关闭",
        "car-door",
        [select("command", "操作", [{"vent", "通风"}, {"close", "关闭"}])] ++
          Enum.map(coord(), &%{&1 | required: false}),
        "旧车型关窗可能需要操作者所在经纬度。请确认没有夹伤风险。"
      ),
      cmd("doors", "sun_roof_control", "天窗", "car-convertible", [
        select("state", "操作", [{"vent", "通风"}, {"close", "关闭"}, {"stop", "停止"}])
      ]),
      cmd("doors", "flash_lights", "闪灯寻车", "car-light-high", [], "仅驻车时可用。"),
      cmd("doors", "honk_horn", "鸣笛寻车", "bullhorn-outline", [], "请留意周围环境及当地鸣笛规定。"),
      cmd("doors", "remote_boombox", "车外扬声器", "volume-high", [
        select("sound", "声音", [{2000, "定位提示音"}, {0, "随机趣味音效"}])
      ]),
      cmd(
        "doors",
        "trigger_homelink",
        "车库门 HomeLink",
        "garage",
        coord() ++ [field("token", "HomeLink 令牌", :password, max: 512)],
        "需已配对的车库门及实际位置，请确认安全距离。"
      ),
      cmd("climate", "auto_conditioning_start", "开启空调", "fan"),
      cmd("climate", "auto_conditioning_stop", "关闭空调", "fan-off", [], "车内有乘员或宠物时请先确认环境安全。"),
      cmd("climate", "set_temps", "双区温度", "thermometer", [
        number("driver_temp", "驾驶侧（°C）", 15, 28, 22),
        number("passenger_temp", "乘客侧（°C）", 15, 28, 22)
      ]),
      cmd("climate", "set_preconditioning_max", "最大除霜", "car-defrost-front", [
        flag("on", "最大除霜"),
        flag("manual_override", "手动覆盖", false)
      ]),
      cmd(
        "climate",
        "set_climate_keeper_mode",
        "驻车温控",
        "dog",
        [select("climate_keeper_mode", "模式", [{0, "关闭"}, {1, "保持温度"}, {2, "爱犬模式"}, {3, "露营模式"}])],
        "请在车内确认模式生效，留意剩余电量。"
      ),
      cmd("climate", "set_cabin_overheat_protection", "驾驶室过热保护", "sun-thermometer-outline", [
        flag("on", "过热保护"),
        flag("fan_only", "仅用风扇", false)
      ]),
      cmd(
        "climate",
        "set_cop_temp",
        "过热保护温度",
        "thermometer-chevron-up",
        [select("cop_temp", "温度", [{0, "低 · 30°C"}, {1, "中 · 35°C"}, {2, "高 · 40°C"}])],
        "单独调整阈值不会开启保护。"
      ),
      cmd("climate", "set_bioweapon_mode", "生物武器防御模式", "air-filter", [
        flag("on", "高效空气过滤"),
        flag("manual_override", "手动覆盖", false)
      ]),
      cmd("climate", "remote_seat_heater_request", "座椅加热", "car-seat-heater", [
        select("seat_position", "座椅", @heaters),
        select("level", "加热档位", @levels)
      ]),
      cmd("climate", "remote_seat_cooler_request", "座椅通风", "car-seat-cooler", [
        select("seat_position", "座椅", @front),
        select("seat_cooler_level", "通风档位", [{1, "关闭"}, {2, "低"}, {3, "中"}, {4, "高"}])
      ]),
      cmd("climate", "remote_auto_seat_climate_request", "座椅自动温控", "car-seat", [
        select("auto_seat_position", "座椅", @front),
        flag("auto_climate_on", "自动温控")
      ]),
      cmd("climate", "remote_steering_wheel_heater_request", "方向盘加热", "steering", [
        flag("on", "方向盘加热")
      ]),
      cmd("climate", "remote_auto_steering_wheel_heat_climate_request", "方向盘自动加热", "steering", [
        flag("on", "自动加热")
      ]),
      cmd("climate", "remote_steering_wheel_heat_level_request", "方向盘加热档位", "steering", [
        select("level", "档位", [{0, "关闭"}, {1, "低"}, {2, "高"}])
      ]),
      cmd("power", "charge_start", "开始充电", "battery-charging"),
      cmd("power", "charge_stop", "停止充电", "battery-off-outline"),
      cmd("power", "set_charge_limit", "充电上限", "battery-80", [
        int("percent", "目标电量（%）", 50, 100, 80)
      ]),
      cmd(
        "power",
        "set_charging_amps",
        "充电电流",
        "current-ac",
        [int("charging_amps", "电流（A）", 1, 80)],
        "请勿超过插座、充电设备及线路额定电流。"
      ),
      cmd("power", "charge_port_door_open", "打开充电口", "ev-plug-tesla"),
      cmd("power", "charge_port_door_close", "关闭充电口", "ev-plug-tesla"),
      cmd("power", "charge_standard", "标准充电模式", "battery-medium"),
      cmd("power", "charge_max_range", "长途充电模式", "battery-high", [], "按长途所需的最大续航充电。"),
      cmd(
        "plan",
        "add_charge_schedule",
        "设置充电计划",
        "calendar-clock",
        schedule() ++
          [
            flag("start_enabled", "指定开始时间", true),
            %{time("start_time", "开始充电") | required: false},
            flag("end_enabled", "指定结束时间", false),
            %{time("end_time", "结束充电") | required: false}
          ],
        "车辆当地时间。输入已有编号可修改该计划。"
      ),
      cmd("plan", "remove_charge_schedule", "删除充电计划", "calendar-remove-outline", [
        int("id", "充电计划编号", 1, 9_007_199_254_740_991)
      ]),
      cmd(
        "plan",
        "add_precondition_schedule",
        "设置出发计划",
        "calendar-arrow-right",
        schedule() ++ [time("precondition_time", "出发时间")],
        "按车辆当地时间提前调节电池和座舱温度。"
      ),
      cmd("plan", "remove_precondition_schedule", "删除出发计划", "calendar-remove-outline", [
        int("id", "出发计划编号", 1, 9_007_199_254_740_991)
      ]),
      cmd(
        "plan",
        "set_scheduled_charging",
        "旧版定时充电",
        "clock-outline",
        [flag("enable", "定时充电"), time("time", "车辆当地时间")],
        "适合 2024.26 之前的车机版本。"
      ),
      cmd(
        "plan",
        "set_scheduled_departure",
        "旧版预约出发",
        "clock-check-outline",
        [
          flag("enable", "预约出发"),
          time("departure_time", "出发时间"),
          flag("preconditioning_enabled", "提前温控", true),
          flag("preconditioning_weekdays_only", "仅工作日温控", false),
          flag("off_peak_charging_enabled", "低谷充电", false),
          flag("off_peak_charging_weekdays_only", "仅工作日低谷充电", false),
          time("end_off_peak_time", "低谷结束时间")
        ],
        "适合 2024.26 之前的车机版本。"
      ),
      cmd("travel", "navigation_request", "发送目的地", "navigation-variant-outline", [
        text("destination", "输入地名或详细地址", 360)
      ]),
      cmd(
        "travel",
        "navigation_gps_request",
        "按坐标导航",
        "crosshairs-gps",
        coord() ++ [int("order", "途经顺序", 1, 25, 1)]
      ),
      cmd("travel", "navigation_sc_request", "导航到超级充电站", "ev-station", [
        int("id", "超级充电站编号", 1, 9_007_199_254_740_991),
        int("order", "途经顺序", 1, 25, 1)
      ]),
      cmd("travel", "navigation_waypoints_request", "发送多途经点", "map-marker-path", [
        field("waypoints", "按顺序输入地点 ID，以逗号分隔", :waypoints,
          max: 2500,
          placeholder: "refId:ChIJ…,refId:ChIJ…"
        )
      ]),
      cmd("travel", "upcoming_calendar_entries", "发送日历行程", "calendar-text-outline", [
        field("calendar_data", "车机日历数据（JSON 对象）", :json, max: 16000)
      ]),
      cmd("travel", "media_toggle_playback", "播放或暂停", "play-pause"),
      cmd("travel", "media_prev_track", "上一首", "skip-previous"),
      cmd("travel", "media_next_track", "下一首", "skip-next"),
      cmd("travel", "media_prev_fav", "上一个收藏", "heart-outline"),
      cmd("travel", "media_next_fav", "下一个收藏", "heart-multiple-outline"),
      cmd("travel", "media_volume_down", "减小音量", "volume-minus"),
      cmd("travel", "media_volume_up", "增大音量", "volume-plus"),
      cmd(
        "travel",
        "adjust_volume",
        "设置音量",
        "volume-medium",
        [number("volume", "音量（0–10）", 0, 10, 3)],
        "需要车内有人并已允许移动访问。"
      ),
      cmd(
        "security",
        "set_sentry_mode",
        "哨兵模式",
        "shield-search",
        [flag("on", "哨兵模式")],
        "开启后可能阻止休眠并增加耗电。"
      ),
      cmd(
        "security",
        "remote_start_drive",
        "授权无钥匙驾驶",
        "key-wireless",
        [],
        "允许车内人员在短时间内启动车辆。请确认驾驶员身份和现场安全。"
      ),
      cmd("security", "set_valet_mode", "代客泊车模式", "valet", [flag("on", "代客泊车"), pin("password")]),
      cmd("security", "reset_valet_pin", "重置代客泊车 PIN", "key-remove", [], "请先退出代客泊车模式。"),
      cmd(
        "security",
        "guest_mode",
        "访客模式",
        "account-clock-outline",
        [flag("enable", "访客模式")],
        "访客可能通过钥匙卡和二维码取得车辆访问权限。"
      ),
      cmd("security", "set_pin_to_drive", "驾驶 PIN 码", "form-textbox-password", [
        flag("on", "驾驶 PIN 验证"),
        pin("password")
      ]),
      cmd(
        "security",
        "reset_pin_to_drive_pin",
        "重置驾驶 PIN",
        "lock-reset",
        [],
        "需要车主或车队管理员权限，受车辆当前模式限制。"
      ),
      cmd(
        "security",
        "clear_pin_to_drive_admin",
        "管理员清除驾驶 PIN",
        "shield-key-outline",
        [],
        "移除驾驶 PIN 保护，仅车主或车队管理员可用。"
      ),
      cmd("security", "speed_limit_set_limit", "设置限速", "speedometer", [speed()]),
      cmd("security", "speed_limit_activate", "开启限速模式", "speedometer-medium", [pin()]),
      cmd("security", "speed_limit_deactivate", "关闭限速模式", "speedometer-slow", [pin()]),
      cmd("security", "speed_limit_clear_pin", "清除限速 PIN", "lock-reset", [pin()]),
      cmd(
        "security",
        "speed_limit_clear_pin_admin",
        "管理员清除限速 PIN",
        "shield-key-outline",
        [],
        "同时关闭限速模式。仅车主或车队管理员可用。"
      ),
      cmd(
        "family",
        "parental_controls_enable_setting",
        "设置家长控制项目",
        "shield-account-outline",
        [
          select("setting", "限制项目", [
            {"SpeedLimit", "车速上限"},
            {"Acceleration", "加速限制"},
            {"SafetyFeatures", "安全功能"},
            {"Curfew", "宵禁提醒"},
            {"BrowserBlocked", "禁用浏览器"},
            {"TheaterBlocked", "禁用影院"},
            {"ArcadeBlocked", "禁用游戏厅"}
          ]),
          flag("enable", "启用限制")
        ],
        "请先配置限制，再启用家长控制。"
      ),
      cmd(
        "family",
        "parental_controls_set_speed_limit",
        "家长控制限速",
        "speedometer",
        [speed()],
        "先启用车速上限设置，然后设定速度。"
      ),
      cmd("family", "parental_controls_activate", "启用家长控制", "account-child-circle", [pin()]),
      cmd("family", "parental_controls_deactivate", "关闭家长控制", "account-child", [pin()]),
      cmd(
        "family",
        "parental_controls_clear_pin_admin",
        "管理员清除家长 PIN",
        "shield-key-outline",
        [],
        "仅车主或车队管理员可用。"
      ),
      cmd("software", "set_vehicle_name", "修改车辆名称", "pencil-outline", [
        text("vehicle_name", "新名称", 32)
      ]),
      cmd(
        "software",
        "schedule_software_update",
        "预约安装软件",
        "cloud-download-outline",
        [int("offset_min", "多少分钟后开始安装", 1, 10080, 30)],
        "安装期间车辆无法驾驶。请先安全驻车并预留足够时间。"
      ),
      cmd(
        "software",
        "cancel_software_update",
        "取消安装倒计时",
        "timer-cancel-outline",
        [],
        "安装已经开始时无法取消。"
      ),
      cmd(
        "software",
        "erase_user_data",
        "清除车机用户数据",
        "delete-alert-outline",
        [],
        "不可恢复。仅在车辆驻车且处于访客模式时使用。此操作会清除车机上的用户数据。"
      )
    ]
  end

  defp energy_read(id, label, icon, fields \\ []) do
    op("energy", id, label, icon, [site() | fields], target: :site, scopes: @energy)
  end

  defp storage(id, label, icon, fields, help \\ nil) do
    op("storage", id, label, icon, [site() | fields],
      target: :site,
      scopes: @energy_write,
      kind: :write,
      help: help
    )
  end

  defp business(id, label, scope, fields, opts \\ []) do
    op(
      "business",
      id,
      label,
      "domain",
      fields,
      Keyword.merge([partner: true, scopes: [scope]], opts)
    )
  end

  def resources do
    [
      op("vehicle", "vehicle", "联网状态", "access-point-network", [],
        help: "仅查询 Tesla 云端的车辆摘要，不读实时详情。"
      ),
      op("vehicle", "vehicle_data_cached", "读取云端缓存", "cloud-clock-outline", [],
        help: "休眠、离线时也可查询，不会唤醒车辆。数据可能已过时，以各分区上报时间为准。"
      ),
      op(
        "vehicle",
        "vehicle_data",
        "读取一次实时详情",
        "car-connected",
        [
          select(
            "sections",
            "读取范围",
            [
              {"normal", "车辆、电池与温控"},
              {"schedule", "充电和出发计划"},
              {"location", "位置和驾驶状态"},
              {"all", "全部可读分区（含位置）"}
            ],
            "normal"
          )
        ],
        online: true,
        help: "只在车辆在线时读取一次，可能延长在线时长并产生费用。位置访问会在车机显示。"
      ),
      op("vehicle", "wake_up", "手动唤醒", "power-sleep", [],
        kind: :write,
        help: "手动唤醒需要再次验证身份，可能增加静置耗电。不会接着读取详情或执行其他指令。"
      ),
      op(
        "vehicle",
        "nearby_charging_sites",
        "附近充电站",
        "ev-station",
        [
          int("count", "最多显示站点数", 1, 50, 10),
          int("radius", "搜索半径（英里）", 1, 100, 25),
          flag("detail", "包含详情", true)
        ],
        location: true,
        online: true
      ),
      op("care", "recent_alerts", "近期警报", "alert-outline", []),
      op("care", "service_data", "当前服务状态", "wrench-outline", []),
      op("care", "service_history", "维修保养历史", "clipboard-text-clock-outline", pagination()),
      op("care", "service_visit", "维修工单与费用", "clipboard-list-outline", [
        identifier("service_visit_id", "服务记录 ID")
      ]),
      op("care", "warranty_details", "车辆保修", "shield-check-outline", []),
      op("care", "options", "出厂配置", "car-cog", []),
      op("care", "eligible_upgrades", "可选升级", "trending-up", []),
      op("care", "eligible_subscriptions", "可订阅功能", "star-outline", []),
      op("software", "release_notes", "软件发行说明", "text-box-outline", [
        select("staged", "版本", [{false, "当前版本"}, {true, "待更新版本"}], false),
        select("language", "语言", [{"zh", "中文"}, {"en", "英文"}], "zh")
      ]),
      op("access", "fleet_status", "钥匙配对与固件", "key-link", []),
      op("access", "mobile_enabled", "手机访问状态", "cellphone-check", [], scopes: @controls),
      op("access", "drivers", "授权驾驶员", "account-group-outline", []),
      op(
        "access",
        "drivers_remove",
        "移除驾驶员",
        "account-minus-outline",
        [identifier("share_user_id", "共享用户 ID")],
        scopes: @controls,
        kind: :write,
        help: "指定驾驶员将失去车辆访问权限。请先从驾驶员列表核对 ID。"
      ),
      op("access", "share_invites", "共享邀请列表", "email-multiple-outline", pagination()),
      op("access", "share_invites_create", "创建共享邀请", "account-plus-outline", [],
        scopes: @controls,
        kind: :write,
        help: "邀请 24 小时内有效。接受后对方将获得位置和远程控制等权限，请仅分享给可信驾驶员。"
      ),
      op(
        "access",
        "share_invites_revoke",
        "撤销邀请",
        "email-remove-outline",
        [identifier("id", "邀请编号")],
        scopes: @controls,
        kind: :write
      ),
      op(
        "access",
        "share_invites_redeem",
        "接受驾驶邀请",
        "email-check-outline",
        [field("code", "邀请代码", :password, max: 512)],
        target: :account,
        scopes: @controls,
        kind: :write,
        help: "授权给当前 Tesla 账号。接受后可重新授权同步车辆清单。"
      ),
      op(
        "bills",
        "charging_history",
        "超级充电账单",
        "receipt-text-outline",
        [int("pageNo", "页码", 1, 10000, 1), int("pageSize", "每页数量", 1, 50, 10)] ++
          Enum.map(date_range(), &%{&1 | required: false}),
        scopes: ~w(vehicle_charging_cmds),
        help: "仅显示当前车辆的记录。可从费用明细中获取 Tesla 提供的 PDF 发票。"
      ),
      op("stream", "fleet_telemetry_config", "车端遥测配置", "access-point-check", []),
      op("stream", "fleet_telemetry_errors", "遥测错误记录", "alert-circle-outline", []),
      op("stream", "fleet_telemetry_delete", "停用车辆遥测", "access-point-off", [],
        kind: :write,
        help: "删除本应用在该车上的遥测配置。保留本站历史，恢复需要重新下发配置。"
      ),
      op("account", "me", "Tesla 账户资料", "account-outline", [],
        scopes: ~w(user_data),
        target: :account
      ),
      op("account", "orders", "待交付订单", "package-variant-closed", [], target: :account),
      op("account", "region", "账户服务区域", "earth", [], target: :account),
      op("account", "list", "授权车辆清单", "car-multiple", pagination(), target: :account),
      op("energy", "products", "我的产品与站点", "home-search-outline", [],
        target: :account,
        scopes: ~w(vehicle_device_data energy_device_data),
        help: "先获取能源站点 ID，后续请求会重新验证站点归属。"
      ),
      energy_read("live_status", "家庭实时功率", "home-lightning-bolt-outline"),
      energy_read("site_info", "站点设备与配置", "home-edit-outline"),
      energy_read("site_status", "储能概览", "home-battery-outline"),
      energy_read("backup_time_remaining", "预计备电时长", "battery-clock-outline"),
      energy_read("charger_live_status", "家充实时状态", "ev-station"),
      energy_read("tariff_rate", "当前电价方案", "cash-clock"),
      energy_read("energy_history", "家庭用电与光伏历史", "chart-timeline-variant", history()),
      energy_read("backup_history", "离网备电记录", "history", history()),
      energy_read("charge_history", "家充历史", "ev-plug-tesla", date_range() ++ [timezone()]),
      storage("backup", "设置备电比例", "battery-50", [
        int("backup_reserve_percent", "保留电量（%）", 0, 100, 20)
      ]),
      storage("off_grid_vehicle_charging_reserve", "停电时车辆充电预留", "car-electric-outline", [
        int("off_grid_vehicle_charging_reserve_percent", "保留电量（%）", 0, 100, 20)
      ]),
      storage("operation", "储能运行模式", "home-switch-outline", [
        select("default_real_mode", "模式", [{"autonomous", "分时控制"}, {"self_consumption", "自发自用"}])
      ]),
      storage("storm_mode", "风暴预警备电", "weather-lightning-rainy", [flag("enabled", "风暴监测")]),
      storage("grid_import_export", "电网充放电规则", "transmission-tower", [
        flag("disallow_charge_from_grid_with_solar_installed", "禁止从电网充电"),
        select("customer_preferred_export_rule", "允许送电", [
          {"battery_ok", "电池和光伏"},
          {"pv_only", "仅光伏"},
          {"never", "禁止送电"}
        ])
      ]),
      storage(
        "time_of_use_settings",
        "分时电价配置",
        "calendar-clock",
        [field("tariff_content_v2", "官方电价表（JSON 对象）", :json, max: 30000)],
        "仅接受 Tesla 的 tariff_content_v2 费率对象，请先读取并核对原电价。"
      ),
      op("business", "enterprise_roles", "企业车辆角色", "account-tie-outline", [],
        scopes: ~w(user_data enterprise_management)
      ),
      op(
        "business",
        "enterprise_payer",
        "指定充电付款人",
        "credit-card-outline",
        [identifier("account_id", "企业账户 ID"), identifier("federation_id", "联合身份 ID")],
        scopes: ~w(enterprise_management),
        kind: :write,
        help: "将改变企业车辆的充电费用承担方。"
      ),
      business("specs", "销售规格与可用电池健康估计", "vehicle_specs", [],
        help: "仅限获准的合作伙伴。官方公布的单次成功查询费用为 0.10 美元。"
      ),
      business(
        "pricing",
        "车型市场价格",
        "vehicle_pricing_info",
        [
          text("market", "市场代码（如 CN）", 2),
          select("model", "车型", [
            {"m3", "Model 3"},
            {"my", "Model Y"},
            {"ms", "Model S"},
            {"mx", "Model X"},
            {"ct", "Cybertruck"}
          ]),
          text("language", "语言代码（如 zh）", 5)
        ],
        target: :account
      ),
      business(
        "charging_sessions",
        "企业车队充电记录",
        "vehicle_charging_cmds",
        date_range() ++ [int("limit", "记录数", 1, 100, 20), int("offset", "从第几条开始", 0, 100_000, 0)]
      ),
      business("data_report", "历史数据报告申请记录", "vehicle_device_data", [], region: "na"),
      business("request_data_report", "申请历史数据报告", "vehicle_device_data", date_range(),
        region: "na",
        kind: :write,
        help: "仅北美获准合作伙伴可用。申请历史数据不提供实时摄像头画面。"
      ),
      business("partner_public_key", "核对应用公钥", "vehicle_device_data", [], target: :account),
      business("partner_errors", "应用遥测错误", "vehicle_device_data", [], target: :account),
      business("partner_error_vins", "异常车辆列表", "vehicle_device_data", [], target: :account),
      business("partner_register", "注册应用域名", "vehicle_device_data", [],
        target: :account,
        kind: :write,
        help: "只使用本服务器配置的域名。已在当前区域完成注册的应用无需重复注册。"
      )
    ]
  end

  defp timezone, do: field("time_zone", "站点时区", :timezone, default: "Asia/Shanghai", max: 64)

  defp history,
    do:
      date_range() ++
        [
          timezone(),
          select(
            "period",
            "统计周期",
            [{"day", "天"}, {"week", "周"}, {"month", "月"}, {"year", "年"}, {"lifetime", "全部"}],
            "day"
          )
        ]
end
