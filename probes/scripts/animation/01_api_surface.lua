-- 问题：做舞蹈播放和编舞要用到的引擎类型和游戏类型，在这个客户端里各有哪些方法（含签名）、字段和属性？
-- 级别：L0（只读运行时类型元数据；不取对象，不调用任何游戏函数）
-- 参数：types（类型全名清单，默认见 DEFAULT_TYPES）；scan（按子串搜索类型名的清单，默认见 DEFAULT_SCAN）；
--       max_argc（签名最多试到几个参数，默认 8）；scan_limit（每个子串最多列多少个类型，默认 60）
-- 可见影响：无
local ctx, args = ...
local N = ctx.Native
if type(N) ~= "table" then return { ok = false, error = "原生桥 LUAMOD_NATIVE 不存在（载荷未注入）" } end

local DEFAULT_TYPES = {
  -- 引擎：资源包、动画、音频
  "UnityEngine.AssetBundle", "UnityEngine.AssetBundleCreateRequest", "UnityEngine.AssetBundleRequest",
  "UnityEngine.Animator", "UnityEngine.Avatar", "UnityEngine.AnimationClip", "UnityEngine.Animation",
  "UnityEngine.HumanPoseHandler", "UnityEngine.HumanTrait",
  "UnityEngine.Playables.PlayableGraph", "UnityEngine.Playables.PlayableOutputExtensions",
  "UnityEngine.Playables.PlayableExtensions", "UnityEngine.Playables.PlayableDirector",
  "UnityEngine.Animations.AnimationClipPlayable", "UnityEngine.Animations.AnimationPlayableOutput",
  "UnityEngine.Animations.AnimationMixerPlayable", "UnityEngine.Animations.AnimationLayerMixerPlayable",
  "UnityEngine.Animations.AnimationPlayableUtilities",
  "UnityEngine.AudioSource", "UnityEngine.AudioClip", "UnityEngine.AudioListener", "UnityEngine.AudioSettings",
  "UnityEngine.Networking.UnityWebRequestMultimedia", "UnityEngine.Networking.DownloadHandlerAudioClip",
  "UnityEngine.SkinnedMeshRenderer",
  -- 游戏：实体、模型、动画驱动
  "Lens.Gameplay.Modules.BigWorld.EntityManager", "Lens.Gameplay.Modules.BigWorld.Entity",
  "Lens.Gameplay.Modules.BigWorld.WorldEntity", "Lens.Gameplay.Modules.BigWorld.AliveEntity",
  "Lens.Gameplay.Modules.BigWorld.HeroEntity", "Lens.Gameplay.Modules.BigWorld.PlayerEntity",
  "Lens.Gameplay.Modules.BigWorld.UIHeroEntity", "Lens.Gameplay.Modules.BigWorld.PhotoEntity",
  "Lens.Gameplay.Modules.BigWorld.NpcEntity", "Lens.Gameplay.Modules.BigWorld.DefaultAvatarEntity",
  "Lens.Gameplay.Modules.BigWorld.EntityHandle", "Lens.Gameplay.Modules.BigWorld.ModelControl",
  "Lens.Gameplay.Modules.BigWorld.EmoteBehavior",
  "Lens.Gameplay.Modules.BigWorld.PlayableAnimator.PlayableAnimator",
  "Lens.Gameplay.Modules.Azur.PlayableUnitManager", "Lens.Gameplay.Modules.Azur.PlayableUnit",
  "Lens.Gameplay.Modules.Azur.PhotoPlayManager", "Lens.Gameplay.Managers.PhotoManager",
  "Lens.Gameplay.UI.Util.GameUtil", "Azur.Gameplay.Timeline.HeroTimelineModule",
  -- 游戏：资源和音频
  "Azur.Gameplay.Core.Asset.AssetManager", "Azur.Gameplay.Core.Asset.PrefabManager",
  "Azur.Gameplay.GameAudioManager",
  -- 游戏：角色表
  "Azur.Gameplay.Table.TDHero", "Azur.Gameplay.Table.TDHeroTable",
  "Azur.Gameplay.Table.TDUnit", "Azur.Gameplay.Table.TDUnitTable",
}
local DEFAULT_SCAN = { "Animancer", "AssetBundle", "AnimationClipPlayable", "AudioManager", "TDHero", "TDNpc", "TDModel" }

local types = type(args.types) == "table" and args.types or DEFAULT_TYPES
local scan = type(args.scan) == "table" and args.scan or DEFAULT_SCAN
local max_argc = math.max(0, math.min(12, tonumber(args.max_argc) or 8))
local scan_limit = math.max(1, math.min(300, tonumber(args.scan_limit) or 60))

local function sorted_keys(set)
  local list = {}
  for name in pairs(set or {}) do list[#list + 1] = tostring(name) end
  table.sort(list)
  return list
end

local report, found, missing = {}, 0, {}
for _, name in ipairs(types) do
  local ok, class = ctx.Try(function() return N.class(name) end)
  if not ok or class == nil then
    missing[#missing + 1] = name
  else
    found = found + 1
    local row = { methods = {}, fields = {}, properties = {} }
    local ok_methods, methods = ctx.Try(function() return N.methods(class) end)
    for _, method in ipairs(ok_methods and sorted_keys(methods) or {}) do
      local signatures = {}
      for argc = 0, max_argc do
        local ok_sig, text = ctx.Try(function() return N.signature(name, method, argc) end)
        if ok_sig and type(text) == "string" and text:find("%(") then signatures[#signatures + 1] = text end
      end
      row.methods[method] = #signatures > 0 and signatures or { "?" }
    end
    local ok_fields, fields = ctx.Try(function() return N.fields(class) end)
    if ok_fields and type(fields) == "table" then
      for index = 1, #fields do row.fields[index] = tostring(fields[index]) end
    end
    local ok_props, props = ctx.Try(function() return N.props(class) end)
    row.properties = ok_props and sorted_keys(props) or {}
    report[name] = row
    ctx.Yield()
  end
end

local scanned = {}
if type(N.scan_types) == "function" then
  for _, text in ipairs(scan) do
    local ok, list = ctx.Try(function() return N.scan_types(text) end)
    local names = {}
    if ok and type(list) == "table" then
      for index = 1, math.min(#list, scan_limit) do names[index] = tostring(list[index]) end
      scanned[text] = { count = #list, first = names }
    else
      scanned[text] = { count = 0, first = {}, error = ok and "no result" or tostring(list):match("^[^\n]*") }
    end
    ctx.Yield()
  end
end

local exported = ctx.ExportJson("animation_api_surface.json", { types = report, missing = missing, scan = scanned })
ctx.Log(string.format("%d types described, %d missing, %d scans", found, #missing, #scan))
return { ok = true, described = found, missing = missing, scan = scanned, export = ctx.SafeValue(exported) }
