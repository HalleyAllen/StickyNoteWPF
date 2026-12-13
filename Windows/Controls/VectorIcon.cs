using System.Windows;
using System.Windows.Controls;
using System.Windows.Media;

namespace StickyNoteWPF;

/// <summary>A shared 24-unit icon canvas, independent of system icon fonts.</summary>
public sealed class VectorIcon : System.Windows.Controls.Control
{
    public static readonly DependencyProperty DataProperty = DependencyProperty.Register(
        nameof(Data), typeof(Geometry), typeof(VectorIcon), new FrameworkPropertyMetadata(null));

    public Geometry? Data
    {
        get => (Geometry?)GetValue(DataProperty);
        set => SetValue(DataProperty, value);
    }
}
