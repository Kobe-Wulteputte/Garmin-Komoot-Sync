import Toybox.Lang;

// Decides what a sync changes; no device or network calls, so it can be unit tested.
module SyncPlan {
    // latest: newest planned tours first, each { "id" => String, "name" => String, "changed" => String? }.
    // deviceNames: names of all courses on the device.
    // appCourses: courses this app installed, each [course, name, tour id or null].
    // installedChanges: tour id => the tour's "changed" value when this app installed it.
    // toUpdate: [tour, old course] for own courses whose tour changed since install (or was installed before changes were stored).
    // duplicates: extra own courses for a tour that already has one; always removed.
    // keepOnlyLatest: own courses whose tour is not among the latest go to toRemove right away;
    // otherwise they go to toCheck and are removed only if Komoot no longer has the tour.
    // The whole plan runs inside one web request callback, which Connect IQ kills ("Watchdog Tripped Error - Code Executed
    // Too Long") when it does too much work. So every name is parsed once here instead of once per tour.
    function plan(latest, deviceNames, appCourses, installedChanges, keepOnlyLatest) {
        var names = indexNames(deviceNames);
        var lowerTourNames = [];
        for (var i = 0; i < latest.size(); i++) {
            lowerTourNames.add(latest[i]["name"].toLower());
        }

        // Own courses with a known tour id; a shortened name is matched against the latest tours.
        var owned = [];
        var ownByTour = {};
        var duplicates = [];
        for (var i = 0; i < appCourses.size(); i++) {
            var tourId = appCourses[i][2];
            if (tourId == null) {
                tourId = matchShortened(shortParts(appCourses[i][1].toLower()), latest, lowerTourNames);
            }
            if (tourId == null) {
                continue;
            }
            var item = [appCourses[i][0], appCourses[i][1], tourId];
            if (ownByTour.hasKey(tourId)) {
                duplicates.add(item);
            } else {
                ownByTour[tourId] = item[0];
                owned.add(item);
            }
        }

        var toAdd = [];
        var toUpdate = [];
        var latestIds = {};
        var onDevice = 0;
        for (var i = 0; i < latest.size(); i++) {
            var tour = latest[i];
            latestIds[tour["id"]] = true;
            var own = ownByTour[tour["id"]];
            var changed = tour["changed"];
            if (own != null && changed != null && !changed.equals(installedChanges[tour["id"]])) {
                toUpdate.add([tour, own]);
            } else if (own != null || isNamedOnDevice(tour["id"], lowerTourNames[i], names)) {
                onDevice++;
            } else {
                toAdd.add(tour);
            }
        }

        var toCheck = [];
        var toRemove = [];
        for (var i = 0; i < owned.size(); i++) {
            if (!latestIds.hasKey(owned[i][2])) {
                (keepOnlyLatest ? toRemove : toCheck).add(owned[i]);
            }
        }

        return { :toAdd => toAdd, :toUpdate => toUpdate, :toCheck => toCheck, :toRemove => toRemove,
                 :duplicates => duplicates, :onDevice => onDevice };
    }

    // Only a definite "not found" removes a course; any other answer keeps it.
    function isGone(responseCode) {
        return responseCode == 404;
    }

    // Device course names parsed once: :exact => lower-case names, :ids => numbers after the last space, :shortened => [digits,
    // name start] of names that may be shortened.
    function indexNames(deviceNames) {
        var exact = {};
        var ids = {};
        var shortened = [];
        for (var i = 0; i < deviceNames.size(); i++) {
            var lower = deviceNames[i].toLower();
            exact[lower] = true;
            var number = trailingNumber(lower);
            if (number != null) {
                ids[number] = true;
            }
            var parts = shortParts(lower);
            if (parts != null) {
                shortened.add(parts);
            }
        }
        return { :exact => exact, :ids => ids, :shortened => shortened };
    }

    // Komoot names its courses "<tour name> <tour id>"; long names are shortened ("<start>... <end of the id>").
    // Garmin Connect uses the bare tour name. names comes from indexNames.
    function isOnDevice(tour, names) {
        return isNamedOnDevice(tour["id"], tour["name"].toLower(), names);
    }

    function isNamedOnDevice(id, lowerName, names) {
        if (names[:exact].hasKey(lowerName) || names[:ids].hasKey(id)) {
            return true;
        }
        var shortened = names[:shortened];
        for (var i = 0; i < shortened.size(); i++) {
            if (matchesParts(shortened[i], id, lowerName)) {
                return true;
            }
        }
        return false;
    }

    // The Komoot tour id at the end of a course name, or null. Komoot ids have 9+ digits; a shorter number is a cut-off id or
    // part of the name, and reading it as an id could remove the wrong course.
    function tourIdOf(courseName) {
        var number = trailingNumber(courseName);
        return number != null && number.length() >= 9 ? number : null;
    }

    // The digits at the end of a name when a space comes before them, or null.
    function trailingNumber(name) {
        var start = digitsStart(name);
        if (start == 0 || start == name.length() || !name.substring(start - 1, start).equals(" ")) {
            return null;
        }
        return name.substring(start, name.length());
    }

    // The id of the one latest tour a shortened course name belongs to, or null when none or several match.
    // parts comes from shortParts; lowerTourNames holds the latest tour names in lower case.
    function matchShortened(parts, latest, lowerTourNames) {
        if (parts == null) {
            return null;
        }
        var found = null;
        for (var i = 0; i < latest.size(); i++) {
            if (matchesParts(parts, latest[i]["id"], lowerTourNames[i])) {
                if (found != null) {
                    return null;
                }
                found = latest[i]["id"];
            }
        }
        return found;
    }

    // "Long walk proposal dagst... 2665" matches a tour whose name starts with "Long walk proposal dagst" and whose id ends
    // with 2665 (Komoot cuts the middle of "<name> <id>").
    function matchesShortened(courseName, tour) {
        var parts = shortParts(courseName.toLower());
        return parts != null && matchesParts(parts, tour["id"], tour["name"].toLower());
    }

    // [digits at the end, name start without the ellipsis] of a lower-case name, or null when either is under 3 characters.
    function shortParts(lowerName) {
        var start = digitsStart(lowerName);
        if (lowerName.length() - start < 3 || start == 0) {
            return null;
        }
        var prefix = withoutEllipsis(lowerName.substring(0, start));
        return prefix.length() >= 3 ? [lowerName.substring(start, lowerName.length()), prefix] : null;
    }

    function matchesParts(parts, id, lowerName) {
        return endsWith(id, parts[0]) && lowerName.find(parts[1]) == 0;
    }

    function digitsStart(text) {
        var chars = text.toCharArray();
        var start = chars.size();
        while (start > 0 && chars[start - 1].toNumber() >= 48 && chars[start - 1].toNumber() <= 57) {
            start--;
        }
        return start;
    }

    // Drops trailing spaces, dots and "…".
    function withoutEllipsis(text) {
        var chars = text.toCharArray();
        var end = chars.size();
        while (end > 0 && (chars[end - 1] == ' ' || chars[end - 1] == '.' || chars[end - 1].toNumber() == 8230)) {
            end--;
        }
        return text.substring(0, end);
    }

    function endsWith(text, suffix) {
        var start = text.length() - suffix.length();
        return start >= 0 && text.substring(start, text.length()).equals(suffix);
    }
}
