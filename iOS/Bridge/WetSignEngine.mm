#import <Foundation/Foundation.h>
#include "WetSignEngine.h"
#include "archive.h"
#include "bundle.h"
#include "third-party/minizip/unzip.h"
#include <mutex>
#include <sstream>
#include <strings.h>

namespace {
constexpr size_t plistLimit = 4 * 1024 * 1024;
std::mutex signingLock;

bool safePath(const std::string &path) {
    if (path.empty() || path.front() == '/' || path.find_first_of("\\:") != std::string::npos ||
        path.find('\0') != std::string::npos || path.find("//") != std::string::npos) return false;
    std::istringstream stream(path);
    std::string component;
    while (std::getline(stream, component, '/')) {
        if (component == "." || component == "..") return false;
    }
    // zsign trims whitespace from ZIP paths before opening them.
    return !std::isspace(static_cast<unsigned char>(path.front())) &&
           !std::isspace(static_cast<unsigned char>(path.back()));
}

bool rootInfo(const std::string &path) {
    const auto slash = path.find('/', 8);
    if (path.compare(0, 8, "Payload/") != 0 || slash == std::string::npos || slash < 13) return false;
    return path.compare(8, 2, "._") != 0 && path.compare(slash - 4, 4, ".app") == 0 &&
           path.compare(slash, std::string::npos, "/Info.plist") == 0;
}

bool readEntry(unzFile archive, size_t length, std::string &data) {
    if (length == 0 || length > plistLimit || unzOpenCurrentFile(archive) != UNZ_OK) return false;
    data.resize(length);
    size_t offset = 0;
    while (offset < length) {
        int count = unzReadCurrentFile(archive, &data[offset], static_cast<unsigned>(length - offset));
        if (count <= 0) break;
        offset += static_cast<size_t>(count);
    }
    const bool complete = unzCloseCurrentFile(archive) == UNZ_OK;
    return offset == length && complete;
}

bool inspect(const char *path, std::string &folder, std::string &info) {
    unzFile archive = unzOpen64(path);
    if (!archive) return false;
    int status = unzGoToFirstFile(archive);
    bool valid = true;
    while (status == UNZ_OK) {
        unz_file_info64 entry{};
        char name[PATH_MAX]{};
        if (unzGetCurrentFileInfo64(archive, &entry, name, sizeof(name), nullptr, 0, nullptr, 0) != UNZ_OK ||
            entry.size_filename >= sizeof(name)) { valid = false; break; }
        const std::string entryPath(name, entry.size_filename);
        if (!safePath(entryPath)) { valid = false; break; }
        if (rootInfo(entryPath)) {
            if (!folder.empty() || entry.uncompressed_size > plistLimit ||
                !readEntry(archive, static_cast<size_t>(entry.uncompressed_size), info)) { valid = false; break; }
            folder = entryPath.substr(0, entryPath.rfind('/'));
        }
        status = unzGoToNextFile(archive);
    }
    unzClose(archive);
    return valid && status == UNZ_END_OF_LIST_OF_FILE && !folder.empty();
}

NSDictionary *properties(NSData *data) {
    id value = data ? [NSPropertyListSerialization propertyListWithData:data options:NSPropertyListImmutable format:nullptr error:nullptr] : nil;
    return [value isKindOfClass:NSDictionary.class] ? value : nil;
}

NSString *stringValue(NSDictionary *plist, NSString *key) {
    id value = plist[key];
    return [value isKindOfClass:NSString.class] ? value : nil;
}

bool validExecutables(const std::string &app) {
    NSString *root = [NSString stringWithUTF8String:app.c_str()];
    if (!root) return false;
    NSDirectoryEnumerator *files = [NSFileManager.defaultManager enumeratorAtPath:root];
    for (NSString *relative in files) {
        if (![relative.lastPathComponent isEqualToString:@"Info.plist"]) continue;
        NSString *extension = relative.stringByDeletingLastPathComponent.pathExtension.lowercaseString;
        if (![(@[@"app", @"appex", @"framework", @"xctest", @""]) containsObject:extension]) continue;
        NSDictionary *plist = properties([NSData dataWithContentsOfFile:[root stringByAppendingPathComponent:relative]]);
        NSString *executable = stringValue(plist, @"CFBundleExecutable");
        if (executable && (![executable isEqualToString:executable.lastPathComponent] ||
                           [executable isEqualToString:@"."] || [executable isEqualToString:@".."])) return false;
    }
    return true;
}

bool covers(const std::string &appID, const std::string &bundleID) {
    size_t dot = appID.find('.');
    if (dot == std::string::npos || bundleID.empty() || dot + 1 == appID.size()) return false;
    auto pattern = appID.substr(dot + 1);
    if (pattern.back() == '*') {
        pattern.pop_back();
        return bundleID.size() > pattern.size() && strncasecmp(bundleID.c_str(), pattern.c_str(), pattern.size()) == 0;
    }
    return strcasecmp(pattern.c_str(), bundleID.c_str()) == 0;
}
}

int32_t wet_sign_read_ipa_info(const char *ipa, char *plist, size_t capacity) {
    std::string folder, info;
    if (!inspect(ipa, folder, info) || info.size() >= capacity) return 0;
    memcpy(plist, info.data(), info.size());
    return static_cast<int32_t>(info.size());
}

int32_t wet_sign_read_ipa_icon(const char *ipa, char *icon, size_t capacity) {
    @autoreleasepool {
        std::string folder, info;
        if (!inspect(ipa, folder, info)) return 0;
        NSDictionary *plist = properties([NSData dataWithBytes:info.data() length:info.size()]);
        NSMutableArray<NSString *> *names = [NSMutableArray array];
        void (^collect)(NSDictionary *) = ^(NSDictionary *dict) {
            NSArray *files = dict[@"CFBundleIconFiles"];
            if (![files isKindOfClass:NSArray.class]) return;
            for (id value in files) {
                if (![value isKindOfClass:NSString.class]) continue;
                NSString *name = [(NSString *)value lastPathComponent];
                if (name.length && ![names containsObject:name]) [names addObject:name];
            }
        };
        NSDictionary *icons = plist[@"CFBundleIcons"];
        if ([icons isKindOfClass:NSDictionary.class]) {
            NSDictionary *primary = icons[@"CFBundlePrimaryIcon"];
            if ([primary isKindOfClass:NSDictionary.class]) collect(primary);
        }
        collect(plist);
        for (NSString *name in @[@"AppIcon", @"Icon"]) {
            if (![names containsObject:name]) [names addObject:name];
        }

        // Pick the highest-scale PNG directly inside the app bundle; inspect() already vetted every path.
        const std::string prefix = folder + "/";
        std::string best;
        int bestScale = 0;
        unzFile archive = unzOpen64(ipa);
        if (!archive) return 0;
        int status = unzGoToFirstFile(archive);
        while (status == UNZ_OK) {
            unz_file_info64 entry{};
            char name[PATH_MAX]{};
            if (unzGetCurrentFileInfo64(archive, &entry, name, sizeof(name), nullptr, 0, nullptr, 0) != UNZ_OK ||
                entry.size_filename >= sizeof(name)) break;
            const std::string path(name, entry.size_filename);
            if (path.compare(0, prefix.size(), prefix) == 0 &&
                path.find('/', prefix.size()) == std::string::npos &&
                entry.uncompressed_size > 0 && entry.uncompressed_size <= plistLimit &&
                entry.uncompressed_size <= capacity) {
                NSString *file = [NSString stringWithUTF8String:path.c_str() + prefix.size()];
                if (file && [file.pathExtension.lowercaseString isEqualToString:@"png"]) {
                    NSString *stem = file.stringByDeletingPathExtension;
                    for (NSString *base in names) {
                        if (![stem hasPrefix:base]) continue;
                        const int scale = [stem hasSuffix:@"@3x"] ? 3 : [stem hasSuffix:@"@2x"] ? 2 : 1;
                        if (scale > bestScale) { bestScale = scale; best = path; }
                        break;
                    }
                }
            }
            status = unzGoToNextFile(archive);
        }

        int32_t length = 0;
        if (!best.empty()) {
            status = unzGoToFirstFile(archive);
            while (status == UNZ_OK) {
                unz_file_info64 entry{};
                char name[PATH_MAX]{};
                if (unzGetCurrentFileInfo64(archive, &entry, name, sizeof(name), nullptr, 0, nullptr, 0) != UNZ_OK ||
                    entry.size_filename >= sizeof(name)) break;
                if (best == std::string(name, entry.size_filename)) {
                    std::string data;
                    if (readEntry(archive, static_cast<size_t>(entry.uncompressed_size), data) &&
                        data.size() >= 8 && memcmp(data.data(), "\x89PNG\r\n\x1a\n", 8) == 0) {
                        memcpy(icon, data.data(), data.size());
                        length = static_cast<int32_t>(data.size());
                    }
                    break;
                }
                status = unzGoToNextFile(archive);
            }
        }
        unzClose(archive);
        return length;
    }
}

int32_t wet_sign_run(const char *ipa, const char *certificate, size_t profile_count,
                     const char *password, const char *bundle_id, const char *work, const char *output,
                     int32_t remove_unsupported_app_groups, char *failed_id, size_t capacity) {
    @autoreleasepool {
        std::lock_guard<std::mutex> lock(signingLock);
        std::string folder, info;
        if (!inspect(ipa, folder, info)) return 1;
        NSDictionary *plist = properties([NSData dataWithBytes:info.data() length:info.size()]);
        const char *original = stringValue(plist, @"CFBundleIdentifier").UTF8String;
        if (!original || !original[0]) return 1;

        std::list<ZSignAsset> assets;
        for (size_t i = 0; i < profile_count; ++i) {
            const auto path = std::string(work) + "/profile-" + std::to_string(i) + ".mobileprovision";
            assets.emplace_back();
            assets.back().removeUnsupportedAppGroups = remove_unsupported_app_groups != 0;
            if (!assets.back().Init("", certificate, path, "", password, false, true, false)) return 2;
        }
        if (assets.empty() || !covers(assets.front().m_strApplicationId, bundle_id[0] ? bundle_id : original)) return 3;

        const std::string extraction = std::string(work) + "/Archive";
        if (!Zip::Extract(ipa, extraction.c_str())) return 4;
        const std::string app = extraction + "/" + folder;
        if (!validExecutables(app)) return 1;

        ZBundle bundle;
        if (!bundle.SignFolder(&assets, app, bundle_id, "", "", {}, {}, true, false, false)) {
            if (!bundle.missingProfile.empty()) {
                strlcpy(failed_id, bundle.missingProfile.c_str(), capacity);
                return 7;
            }
            for (const auto& asset : assets) {
                if (!asset.appGroupFailure.empty()) {
                    strlcpy(failed_id, asset.appGroupFailure.c_str(), capacity);
                    return 8;
                }
            }
            return 5;
        }
        return Zip::Archive(extraction, output, 6) ? 0 : 6;
    }
}
