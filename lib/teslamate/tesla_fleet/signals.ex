defmodule TeslaMate.TeslaFleet.Signals do
  @moduledoc "Typed signal catalogue from Tesla Fleet Telemetry Available Data, 2026-12."
  import Ecto.Query
  alias TeslaMate.Repo

  @groups [
    {"charging", "电池与补能", "battery-charging"},
    {"climate", "座舱舒适", "fan"},
    {"driving", "驾驶动态", "speedometer"},
    {"location", "位置与导航", "map-marker-path"},
    {"media", "媒体播放", "music-note-outline"},
    {"drive_unit", "动力总成", "engine-outline"},
    {"safety", "驾驶安全", "shield-car"},
    {"service", "胎压与检修", "car-tire-alert"},
    {"preferences", "显示偏好", "tune"},
    {"config", "车型配置", "car-cog"},
    {"body", "车身与软件", "car-door"}
  ]
  @catalog %{
    "ACChargingEnergyIn" => {"charging", "交流累计充入", :real, "kWh"},
    "ACChargingPower" => {"charging", "交流充电功率", :real, "kW"},
    "BMSState" => {"charging", "电池管理状态", :enum, ""},
    "BatteryHeaterOn" => {"charging", "电池加热", :boolean, ""},
    "BatteryLevel" => {"charging", "电量", :real, "%"},
    "BmsFullchargecomplete" => {"charging", "满充标记", :boolean, ""},
    "BrickSocMinPercent" => {"charging", "最低电芯组电量", :real, "%"},
    "BrickVoltageMax" => {"charging", "最高组电压", :real, "V"},
    "BrickVoltageMin" => {"charging", "最低组电压", :real, "V"},
    "ChargeAmps" => {"charging", "交流输入电流", :real, "A"},
    "ChargeCurrentRequest" => {"charging", "设定充电电流", :integer, "A"},
    "ChargeCurrentRequestMax" => {"charging", "最大可设电流", :integer, "A"},
    "ChargeEnableRequest" => {"charging", "请求充电", :boolean, ""},
    "ChargeLimitSoc" => {"charging", "充电上限", :integer, "%"},
    "ChargePort" => {"charging", "充电口类型", :enum, ""},
    "ChargePortColdWeatherMode" => {"charging", "低温充电口模式", :boolean, ""},
    "ChargePortDoorOpen" => {"charging", "充电口打开", :boolean, ""},
    "ChargePortLatch" => {"charging", "充电口锁扣", :enum, ""},
    "ChargeRateMilePerHour" => {"charging", "充电增程速度", :real, "mph"},
    "ChargeState" => {"charging", "充电状态", :string, ""},
    "ChargerPhases" => {"charging", "供电相数", :integer, ""},
    "ChargerVoltage" => {"charging", "充电电压", :real, "V"},
    "ChargingCableType" => {"charging", "线缆类型", :enum, ""},
    "DCChargingEnergyIn" => {"charging", "直流累计充入", :real, "kWh"},
    "DCChargingPower" => {"charging", "直流充电功率", :real, "kW"},
    "DCDCEnable" => {"charging", "直流变换器", :boolean, ""},
    "DetailedChargeState" => {"charging", "详细充电状态", :enum, ""},
    "EnergyRemaining" => {"charging", "剩余能量", :real, "kWh"},
    "EstBatteryRange" => {"charging", "动态续航", :real, "mi"},
    "EstimatedHoursToChargeTermination" => {"charging", "充电剩余时间", :real, "h"},
    "ExpectedEnergyPercentAtTripArrival" => {"charging", "预计到达电量", :integer, "%"},
    "FastChargerPresent" => {"charging", "已接入快充", :boolean, ""},
    "FastChargerType" => {"charging", "快充类型", :enum, ""},
    "IdealBatteryRange" => {"charging", "理想续航", :real, "mi"},
    "LifetimeDcChargeEnergyKwh" => {"charging", "累计直流充电", :real, "kWh"},
    "LifetimeEnergyChargedKwh" => {"charging", "累计充入能量", :real, "kWh"},
    "LifetimeEnergyGainedRegen" => {"charging", "累计动能回收", :real, "kWh"},
    "LifetimeEnergyUsed" => {"charging", "累计消耗能量", :real, "kWh"},
    "ModuleTempMax" => {"charging", "最高模组温度", :real, "°C"},
    "ModuleTempMin" => {"charging", "最低模组温度", :real, "°C"},
    "NominalFullPackEnergyKwh" => {"charging", "标称满电能量", :real, "kWh"},
    "NotEnoughPowerToHeat" => {"charging", "加热电量不足", :boolean, ""},
    "NumBrickVoltageMax" => {"charging", "最高电压组编号", :integer, ""},
    "NumBrickVoltageMin" => {"charging", "最低电压组编号", :integer, ""},
    "NumModuleTempMax" => {"charging", "最高温度模组编号", :integer, ""},
    "NumModuleTempMin" => {"charging", "最低温度模组编号", :integer, ""},
    "PackCurrent" => {"charging", "电池包电流", :real, "A"},
    "PackVoltage" => {"charging", "电池包电压", :real, "V"},
    "PowerTransferStatus" => {"charging", "能量传输状态", :enum, ""},
    "PowershareHoursLeft" => {"charging", "外放电剩余时间", :integer, "h"},
    "PowershareInstantaneousPowerKW" => {"charging", "外放电功率", :real, "kW"},
    "PowershareStatus" => {"charging", "外放电状态", :enum, ""},
    "PowershareStopReason" => {"charging", "停止外放电原因", :enum, ""},
    "PowershareType" => {"charging", "外放电类型", :enum, ""},
    "PreconditioningEnabled" => {"charging", "预调温", :boolean, ""},
    "RatedRange" => {"charging", "额定续航", :real, "mi"},
    "ScheduledChargingMode" => {"charging", "预约充电模式", :enum, ""},
    "ScheduledChargingPending" => {"charging", "等待预约充电", :boolean, ""},
    "ScheduledChargingStartTime" => {"charging", "预约充电时间", :timestamp, ""},
    "Soc" => {"charging", "可用电量", :real, "%"},
    "SuperchargerSessionTripPlanner" => {"charging", "超充行程规划", :boolean, ""},
    "TimeToFullCharge" => {"charging", "距充满时间", :real, ""},
    "AutoSeatClimateLeft" => {"climate", "左侧自动座椅温控", :boolean, ""},
    "AutoSeatClimateRight" => {"climate", "右侧自动座椅温控", :boolean, ""},
    "CabinOverheatProtectionMode" => {"climate", "过热保护模式", :enum, ""},
    "CabinOverheatProtectionTemperatureLimit" => {"climate", "过热保护温度", :enum, ""},
    "ClimateKeeperMode" => {"climate", "驻车温控", :enum, ""},
    "ClimateSeatCoolingFrontLeft" => {"climate", "前左座椅通风", :integer, ""},
    "ClimateSeatCoolingFrontRight" => {"climate", "前右座椅通风", :integer, ""},
    "DefrostForPreconditioning" => {"climate", "出发前除霜", :boolean, ""},
    "DefrostMode" => {"climate", "除霜模式", :enum, ""},
    "HvacACEnabled" => {"climate", "空调制冷", :boolean, ""},
    "HvacAutoMode" => {"climate", "空调自动模式", :enum, ""},
    "HvacFanSpeed" => {"climate", "风量", :integer, ""},
    "HvacFanStatus" => {"climate", "风扇状态", :integer, ""},
    "HvacLeftTemperatureRequest" => {"climate", "左侧设定温度", :real, "°C"},
    "HvacPower" => {"climate", "空调电源", :enum, ""},
    "HvacRightTemperatureRequest" => {"climate", "右侧设定温度", :real, "°C"},
    "HvacSteeringWheelHeatAuto" => {"climate", "方向盘自动加热", :boolean, ""},
    "HvacSteeringWheelHeatLevel" => {"climate", "方向盘加热档位", :integer, ""},
    "InsideTemp" => {"climate", "车内温度", :real, "°C"},
    "OutsideTemp" => {"climate", "车外温度", :real, "°C"},
    "RearDefrostEnabled" => {"climate", "后窗除霜", :boolean, ""},
    "RearDisplayHvacEnabled" => {"climate", "后排空调", :boolean, ""},
    "SeatHeaterLeft" => {"climate", "前左座椅加热", :integer, ""},
    "SeatHeaterRearCenter" => {"climate", "后中座椅加热", :integer, ""},
    "SeatHeaterRearLeft" => {"climate", "后左座椅加热", :integer, ""},
    "SeatHeaterRearRight" => {"climate", "后右座椅加热", :integer, ""},
    "SeatHeaterRight" => {"climate", "前右座椅加热", :integer, ""},
    "SeatVentEnabled" => {"climate", "座椅通风", :boolean, ""},
    "WiperHeatEnabled" => {"climate", "雨刮加热", :boolean, ""},
    "BrakePedal" => {"driving", "制动踏板", :boolean, ""},
    "BrakePedalPos" => {"driving", "制动踏板位置", :real, ""},
    "CruiseSetSpeed" => {"driving", "巡航设定速度", :real, ""},
    "DriveRail" => {"driving", "驱动电源", :boolean, ""},
    "Gear" => {"driving", "挡位", :enum, ""},
    "GradeEstimatePercent" => {"driving", "坡度估计", :real, "%"},
    "LateralAcceleration" => {"driving", "横向加速度", :real, ""},
    "LifetimeEnergyUsedDrive" => {"driving", "累计驾驶耗能", :real, "kWh"},
    "LongitudinalAcceleration" => {"driving", "纵向加速度", :real, ""},
    "PedalPosition" => {"driving", "加速踏板位置", :real, ""},
    "RollingResistanceCoefficient" => {"driving", "滚动阻力系数", :real, ""},
    "RouteTrafficMinutesDelay" => {"driving", "路况延误", :real, "min"},
    "SemiCruiseActive" => {"driving", "Semi巡航状态", :boolean, ""},
    "SemiCruiseSpeedLimitMph" => {"driving", "Semi巡航速度上限", :real, "mph"},
    "SemiVehicleMassKg" => {"driving", "Semi整车质量", :integer, ""},
    "VehicleSpeed" => {"driving", "车辆速度", :real, "mph"},
    "DestinationLocation" => {"location", "目的地坐标", :location, ""},
    "DestinationName" => {"location", "目的地名称", :string, ""},
    "GpsAccuracyMeters" => {"location", "定位精度", :real, "m"},
    "GpsHeading" => {"location", "航向", :real, ""},
    "GpsState" => {"location", "定位状态", :boolean, ""},
    "LocatedAtFavorite" => {"location", "在收藏地点", :boolean, ""},
    "LocatedAtHome" => {"location", "在家", :boolean, ""},
    "LocatedAtWork" => {"location", "在公司", :boolean, ""},
    "Location" => {"location", "当前位置", :location, ""},
    "MaxSpeedToReachDestinationMph" => {"location", "到达目的地速度上限", :real, "mph"},
    "MilesToArrival" => {"location", "剩余距离", :real, "mi"},
    "MinutesToArrival" => {"location", "剩余时间", :real, "min"},
    "OriginLocation" => {"location", "起点位置", :location, ""},
    "RouteLastUpdated" => {"location", "路线更新时间", :time, ""},
    "RouteLine" => {"location", "导航路线", :string, ""},
    "MediaAudioVolume" => {"media", "当前音量", :real, ""},
    "MediaAudioVolumeIncrement" => {"media", "音量步长", :real, ""},
    "MediaAudioVolumeMax" => {"media", "音量上限", :real, ""},
    "MediaNowPlayingAlbum" => {"media", "专辑", :string, ""},
    "MediaNowPlayingArtist" => {"media", "艺术家", :string, ""},
    "MediaNowPlayingDuration" => {"media", "曲目时长", :integer, ""},
    "MediaNowPlayingElapsed" => {"media", "已播放", :integer, ""},
    "MediaNowPlayingStation" => {"media", "电台", :string, ""},
    "MediaNowPlayingTitle" => {"media", "曲目", :string, ""},
    "MediaPlaybackSource" => {"media", "播放来源", :string, ""},
    "MediaPlaybackStatus" => {"media", "播放状态", :enum, ""},
    "DiAxleSpeedF" => {"drive_unit", "前轴转速", :real, ""},
    "DiAxleSpeedR" => {"drive_unit", "后轴转速", :real, ""},
    "DiAxleSpeedREL" => {"drive_unit", "左后轴转速", :real, ""},
    "DiAxleSpeedRER" => {"drive_unit", "右后轴转速", :real, ""},
    "DiHeatsinkTF" => {"drive_unit", "前散热器温度", :real, "°C"},
    "DiHeatsinkTR" => {"drive_unit", "后散热器温度", :real, "°C"},
    "DiHeatsinkTREL" => {"drive_unit", "左后散热器温度", :real, "°C"},
    "DiHeatsinkTRER" => {"drive_unit", "右后散热器温度", :real, "°C"},
    "DiInverterTF" => {"drive_unit", "前逆变器温度", :real, "°C"},
    "DiInverterTR" => {"drive_unit", "后逆变器温度", :real, "°C"},
    "DiInverterTREL" => {"drive_unit", "左后逆变器温度", :real, "°C"},
    "DiInverterTRER" => {"drive_unit", "右后逆变器温度", :real, "°C"},
    "DiMotorCurrentF" => {"drive_unit", "前电机电流", :real, "A"},
    "DiMotorCurrentR" => {"drive_unit", "后电机电流", :real, "A"},
    "DiMotorCurrentREL" => {"drive_unit", "左后电机电流", :real, "A"},
    "DiMotorCurrentRER" => {"drive_unit", "右后电机电流", :real, "A"},
    "DiSlaveTorqueCmd" => {"drive_unit", "从动扭矩指令", :real, ""},
    "DiStateF" => {"drive_unit", "前驱动状态", :enum, ""},
    "DiStateR" => {"drive_unit", "后驱动状态", :enum, ""},
    "DiStateREL" => {"drive_unit", "左后驱动状态", :enum, ""},
    "DiStateRER" => {"drive_unit", "右后驱动状态", :enum, ""},
    "DiStatorTempF" => {"drive_unit", "前电机定子温度", :real, "°C"},
    "DiStatorTempR" => {"drive_unit", "后电机定子温度", :real, "°C"},
    "DiStatorTempREL" => {"drive_unit", "左后定子温度", :real, "°C"},
    "DiStatorTempRER" => {"drive_unit", "右后定子温度", :real, "°C"},
    "DiTorqueActualF" => {"drive_unit", "前电机实际扭矩", :real, "Nm"},
    "DiTorqueActualR" => {"drive_unit", "后电机实际扭矩", :real, "Nm"},
    "DiTorqueActualREL" => {"drive_unit", "左后实际扭矩", :real, "Nm"},
    "DiTorqueActualRER" => {"drive_unit", "右后实际扭矩", :real, "Nm"},
    "DiTorquemotor" => {"drive_unit", "电机扭矩", :real, "Nm"},
    "DiVBatF" => {"drive_unit", "前驱动电压", :real, "V"},
    "DiVBatR" => {"drive_unit", "后驱动电压", :real, "V"},
    "DiVBatREL" => {"drive_unit", "左后驱动电压", :real, "V"},
    "DiVBatRER" => {"drive_unit", "右后驱动电压", :real, "V"},
    "Hvil" => {"drive_unit", "高压互锁", :enum, ""},
    "AutomaticBlindSpotCamera" => {"safety", "自动盲区摄像头", :boolean, ""},
    "AutomaticEmergencyBrakingOff" => {"safety", "禁用自动紧急制动", :boolean, ""},
    "AutomaticEmergencyBrakingState" => {"safety", "紧急制动状态", :enum, ""},
    "BlindSpotCollisionWarningChime" => {"safety", "盲区碰撞提示音", :boolean, ""},
    "CruiseFollowDistance" => {"safety", "巡航跟车距离", :enum, ""},
    "DriverSeatBelt" => {"safety", "驾驶员安全带", :boolean, ""},
    "EmergencyLaneDepartureAvoidance" => {"safety", "紧急车道偏离规避", :boolean, ""},
    "ForwardCollisionWarning" => {"safety", "前撞预警", :enum, ""},
    "LaneDepartureAvoidance" => {"safety", "车道偏离防护", :enum, ""},
    "Locked" => {"safety", "车辆上锁", :boolean, ""},
    "MilesSinceReset" => {"safety", "自重置后里程", :real, "mi"},
    "PassengerSeatBelt" => {"safety", "乘客安全带", :enum, ""},
    "PinToDriveEnabled" => {"safety", "驾驶密码保护", :boolean, ""},
    "SelfDrivingMilesSinceReset" => {"safety", "自重置后辅助驾驶里程", :real, "mi"},
    "SpeedLimitWarning" => {"safety", "限速提醒", :enum, ""},
    "IsolationResistance" => {"service", "绝缘电阻", :real, ""},
    "SemitruckTpmsPressureRe1L0" => {"service", "Semi后轴1左外胎压", :real, "bar"},
    "SemitruckTpmsPressureRe1L1" => {"service", "Semi后轴1左内胎压", :real, "bar"},
    "SemitruckTpmsPressureRe1R0" => {"service", "Semi后轴1右外胎压", :real, "bar"},
    "SemitruckTpmsPressureRe1R1" => {"service", "Semi后轴1右内胎压", :real, "bar"},
    "SemitruckTpmsPressureRe2L0" => {"service", "Semi后轴2左外胎压", :real, "bar"},
    "SemitruckTpmsPressureRe2L1" => {"service", "Semi后轴2左内胎压", :real, "bar"},
    "SemitruckTpmsPressureRe2R0" => {"service", "Semi后轴2右外胎压", :real, "bar"},
    "SemitruckTpmsPressureRe2R1" => {"service", "Semi后轴2右内胎压", :real, "bar"},
    "TpmsHardWarnings" => {"service", "严重胎压告警", :flags, ""},
    "TpmsLastSeenPressureTimeFl" => {"service", "左前压力测量时间", :timestamp, ""},
    "TpmsLastSeenPressureTimeFr" => {"service", "右前压力测量时间", :timestamp, ""},
    "TpmsLastSeenPressureTimeRl" => {"service", "左后压力测量时间", :timestamp, ""},
    "TpmsLastSeenPressureTimeRr" => {"service", "右后压力测量时间", :timestamp, ""},
    "TpmsPressureFl" => {"service", "左前胎压", :real, "bar"},
    "TpmsPressureFr" => {"service", "右前胎压", :real, "bar"},
    "TpmsPressureRl" => {"service", "左后胎压", :real, "bar"},
    "TpmsPressureRr" => {"service", "右后胎压", :real, "bar"},
    "TpmsSoftWarnings" => {"service", "胎压提醒", :flags, ""},
    "Setting24HourTime" => {"preferences", "24小时制", :boolean, ""},
    "SettingChargeUnit" => {"preferences", "充电单位", :enum, ""},
    "SettingDistanceUnit" => {"preferences", "距离单位", :enum, ""},
    "SettingTemperatureUnit" => {"preferences", "温度单位", :enum, ""},
    "SettingTirePressureUnit" => {"preferences", "胎压单位", :enum, ""},
    "CarType" => {"config", "车型", :enum, ""},
    "EfficiencyPackage" => {"config", "能效套件", :string, ""},
    "EuropeVehicle" => {"config", "欧版车辆", :boolean, ""},
    "ExteriorColor" => {"config", "车漆", :string, ""},
    "OffroadLightbarPresent" => {"config", "越野灯带", :boolean, ""},
    "RearSeatHeaters" => {"config", "后排加热硬件", :string, ""},
    "RemoteStartEnabled" => {"config", "允许远程启动", :boolean, ""},
    "RightHandDrive" => {"config", "右舵", :boolean, ""},
    "RoofColor" => {"config", "车顶颜色", :string, ""},
    "SunroofInstalled" => {"config", "天窗配置", :enum, ""},
    "Trim" => {"config", "车型版本", :string, ""},
    "VehicleName" => {"config", "车辆名称", :string, ""},
    "Version" => {"config", "软件版本", :string, ""},
    "WheelType" => {"config", "轮毂", :string, ""},
    "AccessoryRail" => {"body", "附件电源", :boolean, ""},
    "Cabin12vPortKeepOn" => {"body", "保持12V供电", :enum, ""},
    "Cabin48vPortKeepOn" => {"body", "保持48V供电", :enum, ""},
    "CenterDisplay" => {"body", "中控屏状态", :enum, ""},
    "CurrentLimitMph" => {"body", "当前限速", :real, "mph"},
    "DoorState" => {"body", "车门与行李箱", :flags, ""},
    "DriverSeatOccupied" => {"body", "驾驶员在座", :boolean, ""},
    "FdWindow" => {"body", "左前车窗", :enum, ""},
    "FpWindow" => {"body", "右前车窗", :enum, ""},
    "GuestModeEnabled" => {"body", "访客模式", :boolean, ""},
    "GuestModeMobileAccessState" => {"body", "访客手机权限", :enum, ""},
    "HomelinkDeviceCount" => {"body", "车库门数量", :integer, ""},
    "HomelinkNearby" => {"body", "附近车库门", :boolean, ""},
    "LightsHazardsActive" => {"body", "双闪灯", :boolean, ""},
    "LightsHighBeams" => {"body", "远光灯", :boolean, ""},
    "LightsTurnSignal" => {"body", "转向灯", :enum, ""},
    "Odometer" => {"body", "里程表", :real, "mi"},
    "PairedPhoneKeyAndKeyFobQty" => {"body", "已配对钥匙数量", :integer, ""},
    "RdWindow" => {"body", "左后车窗", :enum, ""},
    "RemoteStartActive" => {"body", "远程启动中", :boolean, ""},
    "RpWindow" => {"body", "右后车窗", :enum, ""},
    "SelfDrivingSoftwareVersion" => {"body", "辅助驾驶版本", :string, ""},
    "SemiTrailerLatched" => {"body", "Semi拖车已连接", :boolean, ""},
    "SemitruckPassengerSeatFoldPosition" => {"body", "Semi乘客座椅折叠", :enum, ""},
    "SemitruckTractorParkBrakeStatus" => {"body", "Semi牵引车驻车制动", :enum, ""},
    "SemitruckTrailerParkBrakeStatus" => {"body", "Semi拖车驻车制动", :enum, ""},
    "SentryMode" => {"body", "哨兵模式", :enum, ""},
    "ServiceMode" => {"body", "服务模式", :boolean, ""},
    "SoftwareUpdateAvailable" => {"body", "可用更新", :boolean, ""},
    "SoftwareUpdateDownloadPercentComplete" => {"body", "下载进度", :integer, "%"},
    "SoftwareUpdateExpectedDurationMinutes" => {"body", "预计更新时间", :integer, "min"},
    "SoftwareUpdateInProgress" => {"body", "更新中", :boolean, ""},
    "SoftwareUpdateInstallationPercentComplete" => {"body", "安装进度", :integer, "%"},
    "SoftwareUpdateScheduledStartTime" => {"body", "预约更新时间", :timestamp, ""},
    "SoftwareUpdateVersion" => {"body", "更新版本", :string, ""},
    "SpeedLimitMode" => {"body", "限速模式", :boolean, ""},
    "TonneauOpenPercent" => {"body", "货厢盖开度", :real, "%"},
    "TonneauPosition" => {"body", "货厢盖位置", :enum, ""},
    "TonneauTentMode" => {"body", "货厢帐篷模式", :enum, ""},
    "ValetModeEnabled" => {"body", "代客泊车模式", :boolean, ""}
  }

  @snapshot %{
    "BatteryLevel" => :battery_level,
    "Soc" => :usable_battery_level,
    "ChargeLimitSoc" => :charge_limit_soc,
    "Odometer" => :odometer,
    "RatedRange" => :rated_battery_range_km,
    "IdealBatteryRange" => :ideal_battery_range_km,
    "EstBatteryRange" => :est_battery_range_km,
    "InsideTemp" => :inside_temp,
    "OutsideTemp" => :outside_temp,
    "PackVoltage" => :pack_voltage,
    "PackCurrent" => :pack_current,
    "VehicleSpeed" => :speed,
    "Locked" => :locked,
    "ChargePortDoorOpen" => :charge_port_door_open,
    "DriverSeatOccupied" => :is_user_present,
    "PreconditioningEnabled" => :is_preconditioning,
    "SentryMode" => :sentry_mode,
    "Gear" => :shift_state,
    "TpmsPressureFl" => :tpms_pressure_fl,
    "TpmsPressureFr" => :tpms_pressure_fr,
    "TpmsPressureRl" => :tpms_pressure_rl,
    "TpmsPressureRr" => :tpms_pressure_rr,
    "Version" => :version,
    "BMSState" => :bms_state,
    "DoorState" => :door_state,
    "HvacPower" => :is_climate_on,
    "DetailedChargeState" => :charging_state,
    "ChargerVoltage" => :charger_voltage,
    "ChargeAmps" => :charger_actual_current,
    "SoftwareUpdateAvailable" => :update_available,
    "SoftwareUpdateVersion" => :update_version,
    "ACChargingPower" => :ac_charging_power,
    "DCChargingPower" => :dc_charging_power
  }
  @recent ~w(NominalFullPackEnergyKwh BrickSocMinPercent LifetimeEnergyChargedKwh)
  @groups_ids Enum.map(@groups, &elem(&1, 0))
  @sensitive_fields for {k, {"location", _, _, _}} <- @catalog, do: k
  @essential ~w(VehicleSpeed Gear DetailedChargeState Locked SentryMode DriverSeatOccupied ChargePortDoorOpen
    DoorState RatedRange Odometer TpmsPressureFl TpmsPressureFr TpmsPressureRl TpmsPressureRr Version HvacPower)
  def groups, do: @groups
  def fields, do: @catalog
  def known?(field), do: Map.has_key?(@catalog, field)

  def options_valid?(groups),
    do: is_list(groups) and Enum.all?(groups, &(&1 in ["essential" | @groups_ids]))

  # Fleet Telemetry transmits changes, not a periodic position request.
  # Keep companions and any shorter user-defined interval intact.
  def motion_fields(fields) do
    Enum.reduce(
      %{"VehicleSpeed" => 1, "Gear" => 1, "BMSState" => 3, "DetailedChargeState" => 5},
      fields,
      fn {key, seconds}, acc ->
        Map.update(acc, key, %{"interval_seconds" => seconds}, fn value ->
          Map.update(value, "interval_seconds", seconds, &min(&1, seconds))
        end)
      end
    )
  end

  def configure(basic, groups, interval) do
    Enum.reduce(@catalog, basic, fn {key, {group, _, _, _}}, acc ->
      enabled = group in groups or ("essential" in groups and key in @essential)

      if enabled and key not in @recent do
        seconds =
          cond do
            key in ["Gear", "VehicleSpeed", "DetailedChargeState", "Location"] -> interval
            group in ["config", "preferences"] -> max(300, interval)
            true -> max(10, interval)
          end

        Map.put_new(acc, key, %{"interval_seconds" => seconds})
      else
        acc
      end
    end)
    |> motion_fields()
  end

  def location_authorized?(vin) do
    c =
      Repo.one(
        from c in TeslaMate.TeslaFleet.Connection,
          join: user in TeslaMate.Accounts.User,
          on: user.id == c.authorized_by_id,
          join: binding in TeslaMate.Accounts.UserCar,
          on: binding.user_id == user.id,
          join: car in TeslaMate.Log.Car,
          on: car.id == binding.car_id,
          where:
            car.vin == ^vin and is_nil(car.account_archived_at) and user.status == :active and
              is_nil(user.deletion_scheduled_at) and
              fragment("jsonb_exists(?, ?)", c.vehicles, ^vin),
          limit: 1
      )

    c != nil and
      TeslaMate.TeslaFleet.Scopes.location?(
        TeslaMate.TeslaFleet.Scopes.effective(c),
        c.vehicles[vin]
      )
  end

  def accept?(key, vin), do: key not in @sensitive_fields or location_authorized?(vin)

  def normalize(field, raw)
      when field in ~w(TpmsPressureFl TpmsPressureFr TpmsPressureRl TpmsPressureRr) do
    case cast_value(:real, raw) do
      pressure when is_number(pressure) and pressure >= 0 and pressure <= 20 -> pressure
      _ -> nil
    end
  end

  def normalize("VehicleSpeed", raw) do
    case cast_value(:real, raw) do
      speed when is_number(speed) and speed >= 0 and speed <= 250 -> speed
      _ -> nil
    end
  end

  def normalize(key, raw) do
    case @catalog[key] do
      {_, _, type, _} -> cast_value(type, raw)
      _ -> nil
    end
  end

  defp cast_value(:boolean, v) when v in ["true", "false", true, false], do: v in [true, "true"]

  defp cast_value(t, v) when t in [:integer, :real] and is_number(v) and abs(v) < 1.0e13 do
    if t == :real or trunc(v) == v, do: v
  end

  defp cast_value(t, v) when t in [:integer, :real] and is_binary(v) and byte_size(v) < 32 do
    case Float.parse(v) do
      {n, ""} -> cast_value(t, n)
      _ -> nil
    end
  end

  defp cast_value(:location, %{"latitude" => lat, "longitude" => lng} = v)
       when is_number(lat) and is_number(lng) and abs(lat) <= 90 and abs(lng) <= 180,
       do: Map.take(v, ["latitude", "longitude"])

  defp cast_value(:flags, v) when is_map(v) do
    data =
      for {key, val} <- v,
          is_boolean(val) and is_binary(key) and byte_size(key) <= 40,
          into: %{},
          do: {key, val}

    if map_size(data) in 1..12, do: data
  end

  defp cast_value(:timestamp, v) when is_integer(v) and v > 0, do: v

  defp cast_value(t, v)
       when t in [:enum, :string, :time, :timestamp] and is_binary(v) and byte_size(v) in 1..4096,
       do: v

  defp cast_value(_, _), do: nil

  def for_car(car) do
    data = rows(car.id, Map.keys(@catalog)) |> Map.new(&{&1.field, &1})

    show_location = location_authorized?(car.vin)

    now = DateTime.utc_now()

    for {key, {group, label, _, unit}} <- Enum.sort_by(@catalog, fn {field, _} -> field end),
        show_location or group != "location" do
      reading = data[key]
      at = reading && reading.measured_at
      value = reading && reading.data["value"]

      status =
        cond do
          is_nil(reading) -> :missing
          is_nil(value) -> :invalid
          DateTime.diff(now, at) in -5..120 -> :fresh
          true -> :last
        end

      %{
        key: key,
        label: label,
        group: group,
        value: display(value, unit),
        at: at,
        received: reading && reading.received_at,
        status: status
      }
    end
  end

  def snapshot(car_id), do: Map.get(snapshots([car_id]), car_id, %{})

  def vehicle_snapshot(car) do
    keys = Map.merge(@snapshot, %{"Location" => :location, "GpsHeading" => :gps_heading})
    data = Map.get(snapshots([car.id], keys), car.id, %{})

    if Map.has_key?(data, :location) or Map.has_key?(data, :gps_heading) do
      base = Map.drop(data, [:location, :gps_heading])

      if location_authorized?(car.vin) do
        base = if data[:gps_heading], do: Map.put(base, :heading, data.gps_heading), else: base

        case data[:location] do
          %{at: at, value: %{"latitude" => lat, "longitude" => lng}} ->
            base
            |> Map.put(:latitude, %{value: lat, at: at})
            |> Map.put(:longitude, %{value: lng, at: at})

          _ ->
            base
        end
      else
        base
      end
    else
      data
    end
  end

  # One query for the vehicle list, even with many cars. Position signals
  # stay out of the list; only a single authorized dashboard can request them.
  def snapshots(ids), do: snapshots(ids, @snapshot)

  defp snapshots(ids, keys) do
    names = Map.keys(keys)

    Repo.all(
      from r in "fleet_readings",
        where: r.car_id in ^ids and r.field in ^names,
        select: %{
          id: r.car_id,
          field: r.field,
          data: r.data,
          at: type(r.measured_at, :utc_datetime_usec)
        }
    )
    |> Enum.reduce(%{}, fn row, acc ->
      value = row.data["value"]
      key = keys[row.field]

      if is_nil(value) or is_nil(key) do
        acc
      else
        {_, _, _, unit} = @catalog[row.field]
        item = %{at: row.at, value: convert(value, unit)}
        Map.put(acc, row.id, interpret(Map.get(acc, row.id, %{}), key, item))
      end
    end)
  end

  defp interpret(acc, :shift_state, %{value: "ShiftState" <> letter} = row)
       when letter in ~w(P R N D),
       do: Map.put(acc, :shift_state, %{row | value: letter})

  defp interpret(acc, :sentry_mode, %{value: "SentryModeState" <> mode} = row)
       when mode in ~w(Off Idle Armed Aware Panic Quiet),
       do: Map.put(acc, :sentry_mode, %{row | value: mode != "Off"})

  defp interpret(acc, :is_climate_on, %{value: "HvacPowerState" <> mode} = row)
       when mode in ~w(Off On Precondition OverheatProtect),
       do: Map.put(acc, :is_climate_on, %{row | value: mode != "Off"})

  defp interpret(acc, :door_state, %{value: flags} = row) when is_map(flags) do
    acc =
      Enum.reduce([{"TrunkFront", :frunk_open}, {"TrunkRear", :trunk_open}], acc, fn {field, key},
                                                                                     out ->
        if is_boolean(flags[field]),
          do: Map.put(out, key, %{row | value: flags[field]}),
          else: out
      end)

    doors = Map.take(flags, ~w(DriverFront PassengerFront DriverRear PassengerRear))

    if map_size(doors) == 4,
      do: Map.put(acc, :doors_open, %{row | value: Enum.any?(Map.values(doors))}),
      else: acc
  end

  defp interpret(acc, key, row), do: Map.put(acc, key, row)

  defp rows(id, keys) do
    Repo.all(
      from r in "fleet_readings",
        where: r.car_id == ^id and r.field in ^keys,
        select: %{
          field: r.field,
          data: r.data,
          measured_at: type(r.measured_at, :utc_datetime_usec),
          received_at: type(r.received_at, :utc_datetime_usec)
        }
    )
  end

  defp convert(value, unit) when is_number(value) and unit in ["mi", "mph"],
    do: Float.round(value * 1.609344, 2)

  defp convert(value, _), do: value

  @words %{
    "BMSStateDrive" => "驱动",
    "BMSStateCharge" => "充电",
    "BMSStateSupport" => "辅助供电",
    "BMSStateStandby" => "待机",
    "HvilStatusOK" => "高压互锁正常",
    "HvilStatusFault" => "高压互锁异常",
    "SentryModeStateArmed" => "已布防",
    "SentryModeStateOff" => "已关闭",
    "SentryModeStatePanic" => "报警",
    "SentryModeStateIdle" => "等待布防",
    "SentryModeStateAware" => "已检测到活动",
    "SentryModeStateQuiet" => "静音",
    "HvacPowerStateOn" => "空调开启",
    "HvacPowerStateOff" => "空调关闭",
    "HvacPowerStatePrecondition" => "预热或预冷",
    "HvacPowerStateOverheatProtect" => "过热保护",
    "DetailedChargeStateCharging" => "充电中",
    "DetailedChargeStateComplete" => "充电完成",
    "DetailedChargeStateDisconnected" => "未连接",
    "DetailedChargeStateStopped" => "已停止",
    "ShiftStateP" => "驻车 P",
    "ShiftStateD" => "前进 D",
    "ShiftStateR" => "倒车 R",
    "ShiftStateN" => "空挡 N",
    "DriverFront" => "主驾",
    "PassengerFront" => "副驾",
    "DriverRear" => "主驾后侧",
    "PassengerRear" => "副驾后侧",
    "TrunkFront" => "前备箱",
    "TrunkRear" => "后备箱"
  }
  def display(nil, _), do: "—"
  def display(true, _), do: "是"
  def display(false, _), do: "否"

  def display(v, _) when is_map(v),
    do: Enum.map_join(v, " · ", fn {k, val} -> "#{@words[k] || k} #{display(val, "")}" end)

  def display(v, unit) when is_number(v) do
    n = convert(v, unit)

    unit =
      case unit do
        "mi" -> "km"
        "mph" -> "km/h"
        u -> u
      end

    val =
      if is_integer(n),
        do: to_string(n),
        else: :erlang.float_to_binary(n, [:compact, decimals: 4])

    String.trim(val <> " " <> unit)
  end

  def display(v, _), do: @words[v] || to_string(v)
end
