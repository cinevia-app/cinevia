/// Oeffnet ein Disc-Abbild (.iso, .img) und waehlt das Dateisystem: UDF zuerst (Blu-ray, UHD,
/// DVD-Bruecke), sonst ISO 9660.
public enum Abbild {
    public static func oeffnen(_ leser: any Bereichsleser, strikt: Bool = false) async throws -> any Dateisystem {
        do {
            return try await UDF.oeffnen(leser, strikt: strikt)
        } catch AbbildFehler.keinBekanntesDateisystem {
            return try await ISO9660.oeffnen(leser)
        }
    }
}
