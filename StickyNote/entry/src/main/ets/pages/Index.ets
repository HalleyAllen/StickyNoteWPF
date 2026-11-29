import { AppRoute, NoteEditorParams } from 'core.navigation';
import { NotesPage, NoteEditorPage } from 'feature.notes';
import { TasksPage, TaskEditorPage } from 'feature.tasks';
import { SettingsPage, ServerSyncPage } from 'feature.settings';
import { AppServices } from '../bootstrap/AppServices';

@Entry
@ComponentV2
struct Index {
  @Local private paths: NavPathStack = new NavPathStack();
  @Local private refreshToken: number = 0;
  @Local private tab: number = 0;
  @Local private archiveTasks: boolean = false;
  private services: AppServices = AppServices.get();

  aboutToAppear(): void {
    this.services.settings.theme().then((theme: string) => this.services.applyTheme(theme)).catch(() => {});
  }

  private closeEditor(): void { this.paths.pop(); this.refreshToken++; }
  private openNote(id: string): void { this.paths.pushPath({ name: AppRoute.NoteEditor, param: new NoteEditorParams(id) }); }
  private openTask(id: string): void { this.paths.pushPath({ name: AppRoute.TaskEditor, param: new NoteEditorParams(id) }); }

  @Builder
  private destination(name: string, param: Object) {
    if (name === AppRoute.NoteEditor) {
      NoteEditorPage({ repository: this.services.notes, noteId: (param as NoteEditorParams).noteId, onClose: () => this.closeEditor() })
    } else if (name === AppRoute.TaskEditor) {
      TaskEditorPage({ repository: this.services.notes, listId: (param as NoteEditorParams).noteId, onClose: () => this.closeEditor() })
    } else if (name === AppRoute.ServerSync) {
      ServerSyncPage({ repository: this.services.notes, session: this.services.sync,
        onClose: () => this.closeEditor(), onChanged: () => { this.refreshToken++; } })
    }
  }

  @Builder
  private tabLabel(label: string, icon: Resource, index: number) {
    Column({ space: 4 }) {
      Row() {
        SymbolGlyph(icon).fontSize(22).fontColor([this.tab === index ? $r('app.color.sn_accent') : $r('app.color.sn_secondary')])
      }.width(52).height(30).borderRadius(15).justifyContent(FlexAlign.Center)
        .backgroundColor(this.tab === index ? $r('app.color.sn_soft') : Color.Transparent)
      Text(label).fontSize(12).fontColor(this.tab === index ? $r('app.color.sn_accent') : $r('app.color.sn_secondary'))
    }.width('100%').height(64).justifyContent(FlexAlign.Center)
      .accessibilityText(label + (this.tab === index ? '，已选中' : ''))
  }

  build() {
    Navigation(this.paths) {
      Tabs({ barPosition: BarPosition.End, index: this.tab }) {
        TabContent() {
          NotesPage({ repository: this.services.notes, refreshToken: this.refreshToken, onEdit: (id: string) => this.openNote(id) })
        }.tabBar(this.tabLabel('便签', $r('sys.symbol.doc_text'), 0))
        TabContent() {
          TasksPage({ repository: this.services.notes, refreshToken: this.refreshToken, onEdit: (id: string) => this.openTask(id) })
        }.tabBar(this.tabLabel('清单', $r('sys.symbol.checkmark_square'), 1))
        TabContent() {
          Column() {
            Row({ space: 12 }) {
              Button('便签归档', { type: ButtonType.Normal }).height(48).borderRadius(8).onClick(() => { this.archiveTasks = false; })
                .backgroundColor(!this.archiveTasks ? $r('app.color.sn_accent') : $r('app.color.sn_surface'))
                .fontColor(!this.archiveTasks ? $r('app.color.sn_on_accent') : $r('app.color.sn_text'))
              Button('清单归档', { type: ButtonType.Normal }).height(48).borderRadius(8).onClick(() => { this.archiveTasks = true; })
                .backgroundColor(this.archiveTasks ? $r('app.color.sn_accent') : $r('app.color.sn_surface'))
                .fontColor(this.archiveTasks ? $r('app.color.sn_on_accent') : $r('app.color.sn_text'))
            }.padding({ top: 16, left: 24, right: 24 }).width('100%')
            Column() {
            if (this.archiveTasks) {
              TasksPage({ repository: this.services.notes, archived: true, refreshToken: this.refreshToken, onEdit: (id: string) => this.openTask(id) })
            } else {
              NotesPage({ repository: this.services.notes, archived: true, refreshToken: this.refreshToken, onEdit: (id: string) => this.openNote(id) })
            }
            }.layoutWeight(1).width('100%')
          }.width('100%').height('100%').backgroundColor($r('app.color.sn_background'))
        }.tabBar(this.tabLabel('归档', $r('sys.symbol.archivebox'), 2))
        TabContent() {
          SettingsPage({ store: this.services.settings, session: this.services.sync,
            onTheme: (theme: string) => this.services.applyTheme(theme),
            onOpenSync: () => this.paths.pushPath({ name: AppRoute.ServerSync, param: new NoteEditorParams() }) })
        }.tabBar(this.tabLabel('设置', $r('sys.symbol.gearshape'), 3))
      }.barHeight(72).barMode(BarMode.Fixed).scrollable(false)
        // Extend the tab bar's paint into the system gesture area, keeping tab hit targets in the safe area.
        .barBackgroundColor($r('app.color.sn_surface'))
        .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.BOTTOM])
        .enabled(!this.services.sync.busy)
        .onChange((index: number) => { this.tab = index; this.refreshToken++; })
        .backgroundColor($r('app.color.sn_surface')).width('100%').height('100%')
    }.hideTitleBar(true).mode(NavigationMode.Stack).navDestination(this.destination).width('100%').height('100%')
      .backgroundColor($r('app.color.sn_surface'))
      .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.BOTTOM])
  }
}
