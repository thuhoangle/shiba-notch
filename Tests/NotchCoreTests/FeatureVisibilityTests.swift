import Testing

@testable import NotchCore

struct FeatureVisibilityTests {
    @Test func everyFeatureButSnapZonesStartsOn() {
        let features = FeatureVisibility()
        for feature in NotchFeature.allCases {
            #expect(features.isOn(feature) == (feature != .snapZones))
        }
    }

    @Test func aChoiceOverridesTheDefault() {
        var features = FeatureVisibility()
        features.set(.shelf, on: false)
        features.set(.snapZones, on: true)
        #expect(!features.isOn(.shelf))
        #expect(features.isOn(.snapZones))
    }

    @Test func storedChoicesRoundTrip() {
        var features = FeatureVisibility()
        features.set(.chat, on: false)
        features.set(.snapZones, on: true)
        let reloaded = FeatureVisibility(stored: features.stored)
        #expect(reloaded == features)
    }

    @Test func unknownKeysAndWrongTypesAreIgnored() {
        let features = FeatureVisibility(stored: [
            "shelf": false, "teleporter": true, "chat": "no", "prs": 0,
        ])
        #expect(features.choices == [.shelf: false])
        #expect(features.isOn(.chat))
        #expect(features.isOn(.prs))
    }

    @Test func nothingStoredMeansDefaults() {
        #expect(FeatureVisibility(stored: nil) == FeatureVisibility())
    }

    @Test func fileDropsNeedShelfOrFileActions() {
        var features = FeatureVisibility()
        #expect(features.takesFileDrops)
        features.set(.shelf, on: false)
        #expect(features.takesFileDrops)
        features.set(.fileActions, on: false)
        #expect(!features.takesFileDrops)
    }
}
