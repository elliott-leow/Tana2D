static NSDictionary *hwm_default_shortcuts(void)
{
    return @{
      @"left":@"ctrl+alt+cmd+left",@"right":@"ctrl+alt+cmd+right",@"up":@"ctrl+alt+cmd+up",@"down":@"ctrl+alt+cmd+down",
      @"move-left":@"ctrl+shift+alt+cmd+left",@"move-right":@"ctrl+shift+alt+cmd+right",
      @"move-up":@"ctrl+shift+alt+cmd+up",@"move-down":@"ctrl+shift+alt+cmd+down",
      @"maximize":@"ctrl+alt+cmd+x",@"tile-screen":@"ctrl+alt+cmd+e",@"fullscreen":@"f11",@"select-window":@"ctrl+alt+cmd+return",@"select-window-alt":@"ctrl+alt+cmd+s",@"fit-focused":@"ctrl+alt+cmd+f",@"actual-size":@"ctrl+alt+cmd+0",
      @"float":@"ctrl+alt+cmd+space",@"float-alt":@"ctrl+shift+alt+cmd+space",
      @"center":@"ctrl+alt+cmd+c",@"home":@"ctrl+alt+cmd+h",@"close":@"ctrl+alt+cmd+q",
      @"terminal":@"ctrl+alt+cmd+t",@"browser":@"ctrl+alt+cmd+o",
      @"previous":@"ctrl+alt+cmd+tab",@"undo":@"ctrl+alt+cmd+z",
      @"redo":@"ctrl+shift+alt+cmd+z",@"spring-browse":@"ctrl+alt+cmd+v",@"preset-width":@"ctrl+alt+cmd+r",
      @"find-window":@"ctrl+alt+cmd+w",@"tidy":@"ctrl+alt+cmd+a",
      @"view-back":@"ctrl+alt+cmd+b",
      @"view-forward":@"ctrl+alt+cmd+n",
      @"save-view":@"ctrl+alt+cmd+d",
      @"recall-view":@"ctrl+alt+cmd+j",
      @"return-window":@"ctrl+alt+cmd+u",
      @"mark-window":@"ctrl+alt+cmd+m",
      @"group-windows":@"ctrl+alt+cmd+g",
      @"clear-marks":@"ctrl+alt+cmd+shift+m",
      @"tile-marked":@"ctrl+alt+cmd+shift+e",
      @"commands":@"ctrl+alt+cmd+p",@"pause":@"ctrl+shift+alt+cmd+p",@"reload-config":@"ctrl+shift+alt+cmd+r"
    };
}
