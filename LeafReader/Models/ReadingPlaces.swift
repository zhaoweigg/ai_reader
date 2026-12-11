/// What an offline lookup can call an area. A missing part was too uncertain to name.
struct AreaLabel: Codable, Hashable {
    var city: String?
    var region: String?
    var country: String?
    init(city: String? = nil, region: String? = nil, country: String? = nil) { self.city = city; self.region = region; self.country = country }
    /// The narrowest name there is.
    var name: String? { city ?? region ?? country }
}
