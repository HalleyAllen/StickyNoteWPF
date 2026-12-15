import { Note } from 'core.model';
import { NoteRepository } from 'core.data';
import { EmptyState, PageHeading, CreateAction, UiTokens, IconAction } from 'common.ui';
import { NotesViewModel } from '../viewmodel/NotesViewModel';

@ComponentV2
export struct NotesPage {
  @Require @Param repository: NoteRepository;
  @Param refreshToken: number = 0;
  @Param archived: boolean = false;
  @Param showHeading: boolean = true;
  @Event onEdit: (id: string) => void = () => {};
  @Local private vm: NotesViewModel = new NotesViewModel();
  @Local private cards: boolean = true;
  @Local private columns: number = 2;

  aboutToAppear(): void { this.vm.archived = this.archived; this.vm.load(this.repository); }
  @Monitor('refreshToken', 'archived')
  onRefresh(): void { this.vm.archived = this.archived; this.vm.load(this.repository); }

  private paper(note: Note): Resource {
    // Tint only explicit warm note colors; default/unknown colors stay neutral.
    const color = note.color;
    if (!/^#(?:[0-9a-fA-F]{6}|[0-9a-fA-F]{8})$/.test(color)) return $r('app.color.sn_surface');
    const rgb = color.length === 9 ? color.slice(3) : color.slice(1);
    const red = parseInt(rgb.slice(0, 2), 16), green = parseInt(rgb.slice(2, 4), 16), blue = parseInt(rgb.slice(4, 6), 16);
    if (red > 120 && green > 100 && blue < green * 0.8 && Math.abs(red - green) < 110) return $r('app.color.sn_paper_yellow');
    if (red > 120 && red > green * 1.2 && red > blue * 1.1) return $r('app.color.sn_paper_pink');
    return $r('app.color.sn_surface');
  }

  build() {
    Column({ space: 20 }) {
      if (this.showHeading) {
      Row({ space: 12 }) {
        Column() {
          PageHeading({ title: '便签', subtitle: this.vm.loading ? '正在读取…' : this.vm.error ? '' : `${this.vm.notes.length} 张便签` })
        }.layoutWeight(1)
        IconAction({ icon: this.cards ? $r('sys.symbol.list_bullet') : $r('sys.symbol.square_grid_2x2'),
          label: this.cards ? '切换列表视图' : '切换卡片视图', quiet: true, onAction: () => { this.cards = !this.cards; } })
      }.width('100%')
      }
      Search({ value: this.vm.query, placeholder: '搜索便签' }).height(46).borderRadius(8)
        .backgroundColor($r('app.color.sn_surface')).fontColor($r('app.color.sn_text'))
        .onChange((value: string) => { this.vm.query = value; }).accessibilityText('搜索便签标题或正文')
      Row() {
        Text(this.archived ? '已归档便签' : '全部便签').fontSize(14).fontWeight(FontWeight.Medium).fontColor($r('app.color.sn_text'))
        Blank()
        if (!this.showHeading) {
          IconAction({ icon: this.cards ? $r('sys.symbol.list_bullet') : $r('sys.symbol.square_grid_2x2'),
            label: this.cards ? '切换列表视图' : '切换卡片视图', quiet: true, onAction: () => { this.cards = !this.cards; } })
        } else { Text('最近创建').fontSize(12).fontColor($r('app.color.sn_secondary')) }
      }.width('100%')
      if (this.vm.loading) {
        LoadingProgress().width(40).layoutWeight(1).color($r('app.color.sn_accent'))
      } else if (this.vm.error) {
        Column() {
          EmptyState({ title: '暂时无法读取', message: this.vm.error, actionLabel: '重试', onAction: () => { this.vm.load(this.repository); } })
        }.layoutWeight(1).justifyContent(FlexAlign.Center)
      } else if (!this.vm.visibleNotes.length) {
        Column() {
          EmptyState({ title: this.vm.query ? '没有找到相关便签' : this.archived ? '还没有归档便签' : '还没有便签',
            message: this.vm.query ? '试试其他关键词。' : this.archived ? '归档的便签可以随时恢复。' : '点击新建，写下第一条记录。' })
        }.layoutWeight(1).justifyContent(FlexAlign.Center)
      } else if (this.cards) {
        Grid() {
          Repeat<Note>(this.vm.visibleNotes).each((entry: RepeatItem<Note>) => {
            GridItem() { this.noteCard(entry) }
          }).key((note: Note) => note.id).virtualScroll()
        }.columnsTemplate(this.columns === 1 ? '1fr' : '1fr 1fr').columnsGap(12).rowsGap(12)
          .layoutWeight(1).width('100%').scrollBar(BarState.Auto)
      } else {
        List() {
          Repeat<Note>(this.vm.visibleNotes).each((entry: RepeatItem<Note>) => {
            ListItem() { this.noteCard(entry) }
          }).key((note: Note) => note.id).virtualScroll()
        }.layoutWeight(1).width('100%')
      }
      if (!this.archived) {
        Row() {
          Blank()
          CreateAction({ label: '新建便签', available: !this.vm.loading && !this.vm.error, onAction: () => this.onEdit('') })
        }.width('100%')
      }
    }.padding({ left: UiTokens.pageInset, right: UiTokens.pageInset, top: this.showHeading ? 24 : 0, bottom: 20 })
      .width('100%').height('100%').backgroundColor($r('app.color.sn_background'))
      .onAreaChange((oldArea: Area, area: Area) => { this.columns = Number(area.width) < 340 ? 1 : 2; })
  }

  @Builder
  private noteCard($$: RepeatItem<Note>) {
    Button({ type: ButtonType.Normal }) {
      Column({ space: 12 }) {
        Text($$.item.title.trim() || '未命名便签').fontSize(17).fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.sn_text')).maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis })
        Text($$.item.text.slice(0, 300) || '还没有正文').fontSize(14).fontColor($r('app.color.sn_secondary'))
          .maxLines(this.cards ? 4 : 2).textOverflow({ overflow: TextOverflow.Ellipsis })
        Blank()
        Row() {
          Text(new Date($$.item.createdAt).toLocaleDateString()).fontSize(12).fontColor($r('app.color.sn_secondary'))
          if ($$.item.isLocked || $$.item.isArchived) { Text(' · 只读').fontSize(12).fontColor($r('app.color.sn_secondary')) }
        }.width('100%')
      }.alignItems(HorizontalAlign.Start).padding(this.cards ? 16 : { top: 16, bottom: 16 }).width('100%')
        .constraintSize({ minHeight: this.cards ? 178 : 112 })
    }.width('100%').borderRadius(this.cards ? UiTokens.cardRadius : 0)
      .backgroundColor(this.cards ? this.paper($$.item) : Color.Transparent)
      .border({ width: { bottom: this.cards ? 0 : 0.5 }, color: $r('app.color.sn_line') })
      .onClick(() => this.onEdit($$.item.id))
  }
}
