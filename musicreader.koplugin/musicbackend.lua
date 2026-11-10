--[[--
Android looping-audio backend for musicreader.koplugin.

Uses Android's android.media.MediaPlayer directly through KOReader's JNI bridge.
No external executable, Java helper, or .dex file is required.
--]]--

local Device = require("device")
local logger = require("logger")

local M = {
    current_path = nil,
    _android = nil,
    _ffi = nil,
    _jni = nil,
    _mp_class = nil,
    _mp_ref = nil,
    _method = {},
    _initialized = false,
    last_error = nil,
}

local function setError(message)
    M.last_error = tostring(message or "Unknown error")
    logger.err("musicreader:", M.last_error)
    return false
end

local function clearError()
    M.last_error = nil
end

-- KOReader's Android launcher currently exports the JNI helper as
-- `android.jni`. Keep `android.JNI` as a harmless compatibility fallback in
-- case a launcher variant exposes the helper under its internal table name.
local function resolveJNI(android)
    local jni_obj = android.jni or android.JNI
    if not jni_obj or not jni_obj.context then
        setError("No usable android.jni helper found")
        return nil
    end
    return jni_obj
end

-- Run work inside KOReader's JNI context without letting a Lua error inside
-- the callback skip JNI:context()'s DetachCurrentThread cleanup.
local function withJNI(label, callback)
    if not (M._jni and M._android and M._android.app and M._android.app.activity) then
        return setError("JNI context unavailable during " .. tostring(label))
    end

    local callback_ok, callback_err = true, nil
    local context_ok, context_err = pcall(function()
        M._jni:context(M._android.app.activity.vm, function(jni)
            callback_ok, callback_err = pcall(callback, jni)
        end)
    end)

    if not context_ok then
        return setError("JNI context failed during " .. tostring(label) .. ": " .. tostring(context_err))
    end
    if not callback_ok then
        return setError("JNI callback failed during " .. tostring(label) .. ": " .. tostring(callback_err))
    end
    return true
end

local function checkException(env)
    if env[0].ExceptionCheck(env) ~= 0 then
        env[0].ExceptionDescribe(env)
        env[0].ExceptionClear(env)
        return true
    end
    return false
end

local function getMethod(env, clazz, name, sig)
    local mid = env[0].GetMethodID(env, clazz, name, sig)
    if checkException(env) or mid == nil then return nil end
    return mid
end

local function isAndroid()
    return Device.isAndroid and Device:isAndroid()
end

function M.init()
    if M._initialized then return true end
    if not isAndroid() then
        return setError("Music playback backend is Android-only")
    end

    local ok_ffi, ffi = pcall(require, "ffi")
    local ok_android, android = pcall(require, "android")
    if not ok_ffi or not ffi or not ok_android or not android then
        return setError("Could not require ffi/android JNI modules")
    end

    M._ffi = ffi
    M._android = android
    M._jni = resolveJNI(android)
    if not M._jni then return false end

    local ready = false
    local ctx_ok = withJNI("init", function(jni)
        local env = jni.env
        local clazz = env[0].FindClass(env, "android/media/MediaPlayer")
        if checkException(env) or clazz == nil then
            setError("android.media.MediaPlayer class not found")
            return
        end

        M._method.init = getMethod(env, clazz, "<init>", "()V")
        M._method.setDataSource = getMethod(env, clazz,
            "setDataSource", "(Ljava/lang/String;)V")
        M._method.prepare = getMethod(env, clazz, "prepare", "()V")
        M._method.setLooping = getMethod(env, clazz, "setLooping", "(Z)V")
        M._method.start = getMethod(env, clazz, "start", "()V")
        M._method.stop = getMethod(env, clazz, "stop", "()V")
        M._method.reset = getMethod(env, clazz, "reset", "()V")
        M._method.release = getMethod(env, clazz, "release", "()V")

        if not M._method.init
            or not M._method.setDataSource
            or not M._method.prepare
            or not M._method.start
            or not M._method.release then
            setError("Required MediaPlayer methods are unavailable")
            env[0].DeleteLocalRef(env, clazz)
            return
        end

        M._mp_class = env[0].NewGlobalRef(env, clazz)
        env[0].DeleteLocalRef(env, clazz)
        ready = M._mp_class ~= nil
    end)
    if not ctx_ok then ready = false end

    M._initialized = ready
    if ready then
        clearError()
        logger.info("musicreader: Android MediaPlayer backend ready")
    elseif not M.last_error then
        setError("MediaPlayer backend initialization failed")
    end
    return ready
end

local function releasePlayer()
    if not M._mp_ref or not M._jni then return end
    local android = M._android
    local mp = M._mp_ref
    M._mp_ref = nil

    withJNI("player release", function(jni)
        local env = jni.env
        if M._method.stop then
            env[0].CallVoidMethod(env, mp, M._method.stop)
            checkException(env)
        end
        if M._method.reset then
            env[0].CallVoidMethod(env, mp, M._method.reset)
            checkException(env)
        end
        if M._method.release then
            env[0].CallVoidMethod(env, mp, M._method.release)
            checkException(env)
        end
        env[0].DeleteGlobalRef(env, mp)
    end)
end

function M.play(path)
    if not path or path == "" then return setError("No audio path was supplied") end
    if not M.init() then return false end

    -- Avoid needless restarts if the caller asks for the same track again.
    if M.current_path == path and M._mp_ref then
        return true
    end

    releasePlayer()
    M.current_path = nil

    -- MediaPlayer.setDataSource(String) expects a filesystem path here.
    -- URI mappings are accepted by mapping.lua for future backends, but this
    -- backend intentionally rejects them rather than failing cryptically.
    if path:match("^[%a][%w+.-]*://") then
        return setError("URI audio sources are not supported yet: " .. tostring(path))
    end

    local test = io.open(path, "rb")
    if not test then
        return setError("Audio file not found: " .. tostring(path))
    end
    test:close()

    local android = M._android
    local ffi = M._ffi
    local ok = false

    local ctx_ok = withJNI("play", function(jni)
            local env = jni.env
            local mp = env[0].NewObject(env, M._mp_class, M._method.init)
            if checkException(env) or mp == nil then
                setError("MediaPlayer() constructor failed")
                return
            end

            local function fail(message)
                setError(tostring(message) .. " " .. tostring(path))
                pcall(function()
                    if M._method.release then
                        env[0].CallVoidMethod(env, mp, M._method.release)
                        checkException(env)
                    end
                end)
                env[0].DeleteLocalRef(env, mp)
            end

            local j_path = env[0].NewStringUTF(env, path)
            env[0].CallVoidMethod(env, mp, M._method.setDataSource, j_path)
            env[0].DeleteLocalRef(env, j_path)
            if checkException(env) then
                fail("setDataSource failed for")
                return
            end

            env[0].CallVoidMethod(env, mp, M._method.prepare)
            if checkException(env) then
                fail("prepare failed for")
                return
            end

            if M._method.setLooping then
                local args = ffi.new("jvalue[1]")
                args[0].z = 1
                env[0].CallVoidMethodA(env, mp, M._method.setLooping, args)
                if checkException(env) then
                    logger.warn("musicreader: MediaPlayer.setLooping failed; track may play only once")
                end
            else
                logger.warn("musicreader: MediaPlayer.setLooping is unavailable; track may play only once")
            end

            env[0].CallVoidMethod(env, mp, M._method.start)
            if checkException(env) then
                fail("start failed for")
                return
            end

            M._mp_ref = env[0].NewGlobalRef(env, mp)
            env[0].DeleteLocalRef(env, mp)
            ok = M._mp_ref ~= nil
    end)
    if not ctx_ok then ok = false end

    if ok then
        clearError()
        M.current_path = path
        logger.info("musicreader: loop-playing", path)
    elseif not M.last_error then
        setError("Playback failed for " .. tostring(path))
    end
    return ok
end

function M.stop()
    releasePlayer()
    M.current_path = nil
end

function M.getStatus()
    return {
        initialized = M._initialized and true or false,
        android_loaded = M._android ~= nil,
        jni_ready = M._jni ~= nil,
        mediaplayer_class = M._mp_class ~= nil,
        player_active = M._mp_ref ~= nil,
        current_path = M.current_path,
        last_error = M.last_error,
    }
end

function M.shutdown()
    M.stop()
    if M._mp_class and M._jni then
        withJNI("shutdown", function(jni)
            jni.env[0].DeleteGlobalRef(jni.env, M._mp_class)
        end)
        M._mp_class = nil
    end
    M._jni = nil
    M._initialized = false
    M._method = {}
end

return M