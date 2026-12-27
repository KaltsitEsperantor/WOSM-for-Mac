import AppKit
import CoreGraphics
import WOSMCore

/// POI point symbols drawn inside point circles, following the original VectorPointSymbolRenderer
/// catalog (normalized to the symbol radius, y pointing down).
enum PointSymbolRenderer {
    enum Symbol {
        case circle, place, food, parking, bikeParking, medical, education, library, transit, train,
             fuel, chargingStation, bank, toilet, safety, fireStation, post, hotel, shop, tourism,
             information, viewpoint, camp, recreation, nature, culture, office, craft, emergency,
             utility, power, recycling, water, drinkingWater, bench, shelter, trafficSignal,
             barrier, air, religion, industrial, home, sports, windTurbine, lighthouse, waterTower
    }

    static func symbol(for feature: MapFeature) -> Symbol? {
        guard feature.geometryType == .point else { return nil }
        var tags: [String: String] = [:]
        for (k, v) in feature.attributes { tags[k.lowercased()] = v.trimmingCharacters(in: .whitespaces).lowercased() }
        func value(_ key: String) -> String? { tags[key] }

        if value("place") != nil { return .place }
        if let amenity = value("amenity") {
            switch amenity {
            case "restaurant", "cafe", "fast_food", "food_court", "bar", "pub", "biergarten", "ice_cream": return .food
            case "bicycle_parking": return .bikeParking
            case "parking", "parking_space", "motorcycle_parking": return .parking
            case "bench": return .bench
            case "shelter": return .shelter
            case "drinking_water", "fountain": return .drinkingWater
            case "recycling", "waste_basket", "waste_disposal", "waste_transfer_station", "sanitary_dump_station": return .recycling
            case "hospital", "clinic", "doctors", "dentist", "pharmacy", "veterinary": return .medical
            case "library": return .library
            case "school", "university", "college", "kindergarten": return .education
            case "bus_station", "ferry_terminal", "taxi": return .transit
            case "charging_station": return .chargingStation
            case "fuel": return .fuel
            case "fire_station": return .fireStation
            case "bank", "atm", "bureau_de_change": return .bank
            case "toilets", "shower": return .toilet
            case "police", "ranger_station": return .safety
            case "post_office", "post_box": return .post
            case "place_of_worship", "grave_yard", "crematorium": return .religion
            case "arts_centre", "cinema", "theatre", "casino", "social_centre", "community_centre", "events_venue": return .recreation
            case "townhall", "courthouse", "embassy", "public_bookcase", "marketplace": return .culture
            default: return .circle
            }
        }
        if value("healthcare") != nil { return .medical }
        if let emergency = value("emergency") { return ["ambulance_station", "defibrillator", "first_aid_kit"].contains(emergency) ? .medical : .emergency }
        if value("shop") != nil { return .shop }
        if let tourism = value("tourism") {
            switch tourism {
            case "hotel", "motel", "hostel", "guest_house", "apartment": return .hotel
            case "information": return .information
            case "museum", "gallery", "artwork": return .culture
            case "camp_site", "camp_pitch": return .camp
            case "viewpoint": return .viewpoint
            case "picnic_site", "wilderness_hut", "alpine_hut": return .shelter
            default: return .tourism
            }
        }
        if let highway = value("highway") {
            if highway == "bus_stop" { return .transit }
            if highway == "traffic_signals" { return .trafficSignal }
            if ["crossing", "stop", "give_way", "turning_circle", "mini_roundabout", "milestone"].contains(highway) { return .barrier }
        }
        if let pt = value("public_transport"), ["station", "platform", "stop_position"].contains(pt) { return .transit }
        if let railway = value("railway"), ["station", "halt", "tram_stop"].contains(railway) { return .train }
        if value("aeroway") != nil { return .air }
        if value("aerialway") != nil { return .transit }
        if let leisure = value("leisure") {
            return ["pitch", "sports_centre", "stadium", "track"].contains(leisure) ? .sports : .recreation
        }
        if value("sport") != nil || value("golf") != nil || value("climbing") != nil { return .sports }
        if value("playground") != nil || value("attraction") != nil { return .recreation }
        if value("historic") != nil { return .culture }
        if let office = value("office") {
            return ["government", "administrative", "diplomatic", "embassy", "consulate"].contains(office) ? .bank : .office
        }
        if value("craft") != nil { return .craft }
        if let natural = value("natural") {
            return ["water", "bay", "spring", "hot_spring", "geyser"].contains(natural) ? .water : .nature
        }
        if value("waterway") != nil { return .water }
        if value("power") != nil { return .power }
        if value("barrier") != nil { return .barrier }
        if let manMade = value("man_made") {
            switch manMade {
            case "lighthouse": return .lighthouse
            case "water_tower": return .waterTower
            case "windmill", "wind_turbine": return .windTurbine
            case "works", "factory", "industrial", "chimney", "crane", "kiln", "silo", "storage_tank", "wastewater_plant", "water_works": return .industrial
            default: return .utility
            }
        }
        if let building = value("building") {
            return ["house", "detached", "apartments", "residential", "bungalow", "dormitory", "hotel", "cabin"].contains(building) ? .home : .industrial
        }
        if value("military") != nil { return .safety }
        if value("seamark") != nil || value("seamark:type") != nil { return .water }
        if value("public_transport") != nil || value("entrance") != nil || value("advertising") != nil || value("club") != nil { return .circle }
        return .circle
    }

    // MARK: - Drawing

    static func draw(_ symbol: Symbol, at center: CGPoint, radius: CGFloat, color: CGColor, context: CGContext?) {
        guard let ctx = context, radius > 1 else { return }
        ctx.saveGState()
        ctx.translateBy(x: center.x, y: center.y)
        ctx.scaleBy(x: radius, y: radius)
        let lineWidth = max(0.8, radius * 0.18) / radius
        ctx.setLineWidth(lineWidth)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        ctx.setStrokeColor(color)
        ctx.setFillColor(color)

        func stroke(_ points: [CGPoint], close: Bool = false) {
            guard let first = points.first else { return }
            ctx.beginPath()
            ctx.move(to: first)
            for p in points.dropFirst() { ctx.addLine(to: p) }
            if close { ctx.closePath() }
            ctx.strokePath()
        }
        func fill(_ points: [CGPoint]) {
            guard let first = points.first else { return }
            ctx.beginPath()
            ctx.move(to: first)
            for p in points.dropFirst() { ctx.addLine(to: p) }
            ctx.closePath()
            ctx.fillPath()
        }
        func fillStroke(_ points: [CGPoint]) {
            guard let first = points.first else { return }
            ctx.beginPath()
            ctx.move(to: first)
            for p in points.dropFirst() { ctx.addLine(to: p) }
            ctx.closePath()
            ctx.drawPath(using: .fillStroke)
        }
        func circle(_ cx: CGFloat, _ cy: CGFloat, _ r: CGFloat, fill fillIt: Bool = false) {
            ctx.beginPath()
            ctx.addEllipse(in: CGRect(x: cx - r, y: cy - r, width: r * 2, height: r * 2))
            if fillIt { ctx.fillPath() } else { ctx.strokePath() }
        }
        func ellipse(_ cx: CGFloat, _ cy: CGFloat, _ rx: CGFloat, _ ry: CGFloat) {
            ctx.beginPath()
            ctx.addEllipse(in: CGRect(x: cx - rx, y: cy - ry, width: rx * 2, height: ry * 2))
            ctx.strokePath()
        }
        func rect(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, fill fillIt: Bool = false, stroke strokeIt: Bool = true) {
            let r = CGRect(x: x, y: y, width: w, height: h)
            ctx.beginPath()
            ctx.addRect(r)
            if fillIt && strokeIt { ctx.drawPath(using: .fillStroke) }
            else if fillIt { ctx.fillPath() }
            else { ctx.strokePath() }
        }
        func roundedRect(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ cr: CGFloat) {
            ctx.beginPath()
            ctx.addPath(CGPath(roundedRect: CGRect(x: x, y: y, width: w, height: h), cornerWidth: cr, cornerHeight: cr, transform: nil))
            ctx.strokePath()
        }
        func dot(_ cx: CGFloat, _ cy: CGFloat, _ r: CGFloat) { circle(cx, cy, r, fill: true) }
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x, y: y) }

        switch symbol {
        case .circle, .tourism:
            if symbol == .tourism {
                fill([p(0, -0.5), p(0.42, 0), p(0, 0.5), p(-0.42, 0)])
                stroke([p(-0.18, 0), p(0.18, 0)])
            }
        case .place:
            circle(0, 0, 0.42)
        case .food:
            stroke([p(-0.22, -0.45), p(-0.22, 0.45)])
            stroke([p(0.18, -0.45), p(0.18, 0.45)])
            stroke([p(-0.38, -0.25), p(-0.06, -0.25)])
        case .parking:
            stroke([p(-0.28, 0.45), p(-0.28, -0.45), p(0.2, -0.45), p(0.2, 0), p(-0.28, 0)])
        case .bikeParking:
            circle(-0.3, 0.2, 0.18)
            circle(0.3, 0.2, 0.18)
            stroke([p(-0.3, 0.2), p(-0.04, -0.2), p(0.3, 0.2)])
            stroke([p(-0.3, 0.2), p(0.08, 0.2), p(-0.18, -0.28)])
        case .medical:
            stroke([p(-0.45, 0), p(0.45, 0)])
            stroke([p(0, -0.45), p(0, 0.45)])
        case .education:
            fill([p(-0.5, -0.08), p(0, -0.42), p(0.5, -0.08), p(0, 0.18)])
            stroke([p(-0.3, 0.34), p(0.3, 0.34)])
        case .library:
            stroke([p(0, -0.38), p(0, 0.38)])
            stroke([p(-0.42, -0.3), p(-0.08, -0.22), p(-0.08, 0.34), p(-0.42, 0.24)], close: true)
            stroke([p(0.08, -0.22), p(0.42, -0.3), p(0.42, 0.24), p(0.08, 0.34)], close: true)
        case .transit:
            rect(-0.46, -0.3, 0.92, 0.58)
            dot(-0.25, 0.34, 0.1)
            dot(0.25, 0.34, 0.1)
        case .train:
            roundedRect(-0.34, -0.42, 0.68, 0.68, 0.12)
            rect(-0.22, -0.28, 0.16, 0.18, fill: true, stroke: false)
            rect(0.06, -0.28, 0.16, 0.18, fill: true, stroke: false)
            stroke([p(-0.22, 0.08), p(0.22, 0.08)])
            stroke([p(-0.2, 0.3), p(-0.36, 0.48)])
            stroke([p(0.2, 0.3), p(0.36, 0.48)])
        case .fuel:
            rect(-0.32, -0.38, 0.46, 0.72)
            stroke([p(0.14, -0.2), p(0.32, -0.34), p(0.32, 0.12)])
            rect(-0.22, -0.2, 0.14, 0.2, fill: true, stroke: false)
        case .chargingStation:
            roundedRect(-0.34, -0.38, 0.68, 0.76, 0.08)
            fill([p(0.08, -0.24), p(-0.16, 0.06), p(-0.02, 0.06), p(-0.1, 0.28), p(0.17, -0.04), p(0.02, -0.04)])
        case .bank:
            let roof = [p(-0.5, -0.16), p(0, -0.48), p(0.5, -0.16)]
            fillStroke(roof)
            rect(-0.44, -0.08, 0.88, 0.42)
            for x in [-0.22, 0, 0.22] as [CGFloat] { stroke([p(x, -0.08), p(x, 0.34)]) }
        case .toilet:
            ellipse(-0.16, -0.12, 0.12, 0.18)
            ellipse(0.16, -0.12, 0.12, 0.18)
            stroke([p(-0.28, 0.2), p(-0.06, -0.02)])
            stroke([p(0.28, 0.2), p(0.06, -0.02)])
            stroke([p(-0.12, 0.12), p(0.12, 0.12)])
        case .safety:
            fillStroke([p(0, -0.48), p(0.34, -0.26), p(0.28, 0.26), p(0, 0.48), p(-0.28, 0.26), p(-0.34, -0.26)])
        case .fireStation:
            fill([p(0.08, -0.5), p(0.02, -0.2), p(0.28, -0.3), p(0.18, -0.04), p(0.42, 0.12), p(0.3, 0.42), p(0, 0.5), p(-0.32, 0.34), p(-0.38, 0.06), p(-0.16, -0.18), p(-0.12, 0.08)])
        case .post:
            rect(-0.46, -0.26, 0.92, 0.52)
            stroke([p(-0.46, -0.26), p(0, 0.04)])
            stroke([p(0.46, -0.26), p(0, 0.04)])
            stroke([p(-0.46, 0.26), p(-0.04, -0.02)])
            stroke([p(0.46, 0.26), p(0.04, -0.02)])
        case .hotel:
            rect(-0.46, -0.2, 0.92, 0.46)
            rect(-0.36, -0.06, 0.22, 0.12, fill: true, stroke: false)
            rect(-0.08, -0.12, 0.28, 0.18, fill: true, stroke: false)
            stroke([p(-0.46, 0.26), p(0.46, 0.26)])
        case .shop:
            rect(-0.34, -0.12, 0.68, 0.56)
            stroke([p(-0.2, -0.12), p(-0.08, -0.38)])
            stroke([p(0.08, -0.38), p(0.2, -0.12)])
            dot(0, 0, 0.08)
        case .information:
            circle(0, 0, 0.42)
            dot(0, -0.2, 0.045)
            stroke([p(0, -0.04), p(0, 0.24)])
        case .viewpoint:
            ellipse(-0.2, 0, 0.22, 0.28)
            ellipse(0.2, 0, 0.22, 0.28)
            stroke([p(-0.42, -0.2), p(-0.5, -0.34)])
            stroke([p(0.42, -0.2), p(0.5, -0.34)])
            stroke([p(-0.08, 0), p(0.08, 0)])
        case .camp:
            stroke([p(-0.46, 0.34), p(0, -0.42), p(0.46, 0.34)], close: true)
            stroke([p(0, 0.34), p(0.08, 0.02), p(0.28, 0.34)])
            stroke([p(-0.48, 0.4), p(0.48, 0.4)])
        case .recreation:
            fill([p(0, -0.48), p(0.14, -0.14), p(0.5, -0.12), p(0.22, 0.1), p(0.32, 0.45), p(0, 0.25), p(-0.32, 0.45), p(-0.22, 0.1), p(-0.5, -0.12), p(-0.14, -0.14)])
        case .nature:
            fill([p(0, -0.5), p(0.4, 0.1), p(0.14, 0.1), p(0.34, 0.42), p(-0.34, 0.42), p(-0.14, 0.1), p(-0.4, 0.1)])
            stroke([p(0, 0.08), p(0, 0.5)])
        case .culture:
            fillStroke([p(-0.46, -0.14), p(0, -0.48), p(0.46, -0.14)])
            stroke([p(-0.38, 0.36), p(0.38, 0.36)])
            for x in [-0.24, 0, 0.24] as [CGFloat] { stroke([p(x, -0.08), p(x, 0.32)]) }
        case .office:
            rect(-0.42, -0.12, 0.84, 0.52)
            stroke([p(-0.18, -0.12), p(-0.18, -0.3), p(0.18, -0.3), p(0.18, -0.12)])
        case .craft:
            stroke([p(-0.36, 0.36), p(0.34, -0.34)])
            stroke([p(-0.42, 0.2), p(-0.2, 0.42)])
            circle(0.28, -0.28, 0.15)
        case .emergency:
            fill([p(0, -0.48), p(0.42, 0.26), p(-0.42, 0.26)])
            stroke([p(0, -0.24), p(0, 0.08)])
            dot(0, 0.25, 0.06)
        case .utility:
            circle(0, 0, 0.32)
            dot(0, 0, 0.1)
            for i in 0..<8 {
                let a = CGFloat(i) * CGFloat.pi / 4.0
                stroke([CGPoint(x: 0.36 * cos(a), y: 0.36 * sin(a)), CGPoint(x: 0.5 * cos(a), y: 0.5 * sin(a))])
            }
        case .power:
            fill([p(0.02, -0.5), p(-0.3, 0.04), p(-0.04, 0.04), p(-0.16, 0.5), p(0.34, -0.14), p(0.08, -0.14)])
        case .recycling:
            let vertices = [p(0, -0.4), p(0.36, 0.22), p(-0.36, 0.22)]
            stroke([vertices[0], vertices[1], vertices[2]], close: true)
            for i in 0..<3 {
                let v = vertices[i]
                let next = vertices[(i + 1) % 3]
                let dx = v.x - next.x, dy = v.y - next.y
                let len = max(0.0001, sqrt(dx * dx + dy * dy))
                let d = CGPoint(x: dx / len, y: dy / len)
                let n = CGPoint(x: -d.y, y: d.x)
                for sign in [-1.0, 1.0] as [CGFloat] {
                    stroke([v, CGPoint(x: v.x - d.x * 0.16 + n.x * 0.08 * sign, y: v.y - d.y * 0.16 + n.y * 0.08 * sign)])
                }
            }
        case .water:
            for y in [-0.18, 0.1, 0.38] as [CGFloat] {
                ctx.beginPath()
                ctx.move(to: p(-0.46, y))
                ctx.addQuadCurve(to: p(0, y), control: p(-0.23, y - 0.18))
                ctx.addQuadCurve(to: p(0.46, y), control: p(0.23, y + 0.18))
                ctx.strokePath()
            }
        case .drinkingWater:
            stroke([p(-0.38, -0.26), p(0.18, -0.26), p(0.18, -0.04), p(0.34, -0.04)])
            fill([p(0.18, 0.02), p(0.36, 0.24), p(0.34, 0.38), p(0.18, 0.44), p(0.02, 0.38), p(0, 0.24)])
        case .bench:
            stroke([p(-0.38, -0.12), p(0.38, -0.12)])
            stroke([p(-0.38, 0.04), p(0.38, 0.04)])
            stroke([p(-0.3, -0.28), p(-0.3, 0.04)])
            stroke([p(0.3, -0.28), p(0.3, 0.04)])
            stroke([p(-0.26, 0.04), p(-0.36, 0.38)])
            stroke([p(0.26, 0.04), p(0.36, 0.38)])
        case .shelter:
            stroke([p(-0.46, 0.34), p(0, -0.4), p(0.46, 0.34)], close: true)
            stroke([p(0, 0.34), p(0, 0.04)])
        case .trafficSignal:
            roundedRect(-0.22, -0.42, 0.44, 0.84, 0.12)
            dot(0, -0.24, 0.07)
            dot(0, 0, 0.07)
            dot(0, 0.24, 0.07)
        case .barrier:
            rect(-0.48, -0.2, 0.96, 0.4)
            rect(-0.32, -0.16, 0.18, 0.32, fill: true, stroke: false)
            rect(0.14, -0.16, 0.18, 0.32, fill: true, stroke: false)
        case .air:
            stroke([p(0, -0.5), p(0, 0.48)])
            stroke([p(-0.5, 0.02), p(0.5, 0.02)])
            stroke([p(-0.24, 0.36), p(0.24, 0.36)])
        case .religion:
            stroke([p(0, -0.48), p(0, 0.42)])
            stroke([p(-0.32, -0.16), p(0.32, -0.16)])
            stroke([p(-0.2, 0.42), p(0.2, 0.42)])
        case .industrial:
            fillStroke([p(-0.48, 0.36), p(-0.48, -0.04), p(-0.2, -0.2), p(-0.2, -0.04), p(0.08, -0.2), p(0.08, -0.04), p(0.42, -0.04), p(0.42, 0.36)])
            stroke([p(0.26, -0.04), p(0.26, -0.42)])
        case .home:
            fillStroke([p(-0.46, -0.02), p(0, -0.44), p(0.46, -0.02), p(0.34, -0.02), p(0.34, 0.42), p(-0.34, 0.42), p(-0.34, -0.02)])
        case .sports:
            circle(0, 0, 0.42)
            circle(0, 0, 0.14)
            for i in 0..<5 {
                let a: CGFloat = -CGFloat.pi / 2 + CGFloat(i) * 72.0 * CGFloat.pi / 180.0
                let ex: CGFloat = 0.3 * cos(a)
                let ey: CGFloat = 0.3 * sin(a)
                stroke([CGPoint(x: 0, y: 0), CGPoint(x: ex, y: ey)])
            }
        case .windTurbine:
            stroke([p(0, -0.12), p(0, 0.46)])
            dot(0, -0.12, 0.07)
            for i in 0..<3 {
                let a: CGFloat = -CGFloat.pi / 2 + CGFloat(i) * 120.0 * CGFloat.pi / 180.0
                let bx: CGFloat = 0.4 * cos(a)
                let by: CGFloat = -0.12 + 0.4 * sin(a)
                stroke([CGPoint(x: 0, y: -0.12), CGPoint(x: bx, y: by)])
            }
        case .lighthouse:
            stroke([p(-0.2, 0.42), p(-0.12, -0.18), p(0.12, -0.18), p(0.2, 0.42)], close: true)
            rect(-0.2, -0.34, 0.4, 0.16)
            stroke([p(0, -0.5), p(0, -0.38)])
            stroke([p(-0.48, -0.32), p(-0.24, -0.24)])
            stroke([p(0.48, -0.32), p(0.24, -0.24)])
        case .waterTower:
            rect(-0.34, -0.36, 0.68, 0.3)
            stroke([p(-0.25, -0.06), p(-0.38, 0.42)])
            stroke([p(0.25, -0.06), p(0.38, 0.42)])
            stroke([p(-0.34, 0.2), p(0.34, 0.2)])
            stroke([p(-0.4, 0.42), p(0.4, 0.42)])
        }
        ctx.restoreGState()
    }
}
