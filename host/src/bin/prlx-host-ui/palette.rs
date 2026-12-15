use eframe::egui::Color32;

pub(crate) struct UiPalette {
    pub background: Color32,
    pub header: Color32,
    pub card: Color32,
    pub card_border: Color32,
    pub text: Color32,
    pub subtle_text: Color32,
    pub accent: Color32,
    pub error: Color32,
    pub warning: Color32,
}
impl UiPalette {
    pub fn light() -> Self {
        Self {
            background: Color32::from_rgb(247, 247, 245),
            header: Color32::WHITE,
            card: Color32::WHITE,
            card_border: Color32::from_rgb(229, 231, 235),
            text: Color32::from_rgb(24, 24, 24),
            subtle_text: Color32::from_rgb(91, 91, 87),
            accent: Color32::from_rgb(112, 39, 200),
            error: Color32::from_rgb(168, 30, 42),
            warning: Color32::from_rgb(140, 78, 0),
        }
    }
    pub fn dark() -> Self {
        Self {
            background: Color32::from_rgb(16, 17, 14),
            header: Color32::from_rgb(25, 26, 22),
            card: Color32::from_rgb(25, 26, 22),
            card_border: Color32::from_rgb(70, 72, 66),
            text: Color32::from_rgb(245, 245, 240),
            subtle_text: Color32::from_rgb(198, 199, 191),
            accent: Color32::from_rgb(185, 144, 255),
            error: Color32::from_rgb(255, 144, 150),
            warning: Color32::from_rgb(255, 196, 111),
        }
    }
}
