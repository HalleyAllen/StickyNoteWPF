import { Note } from 'core.model';
import { NoteRepository } from 'core.data';
import { EmptyState, PageHeading, CreateAction, UiTokens } from 'common.ui';
import { NotesViewModel } from '../viewmodel/NotesViewModel';

@ComponentV2
export struct NotesPage {
  @Require @Param repository: NoteRepository;
  @Param refreshToken: number = 0;
  @Param archived: boolean = false;
  @Event onEdit: (id: string) => void = () => {};
  @Local private vm: NotesViewModel = new NotesViewModel();
  @Local private cards: boolean = true;
  @Local private columns: number = 2;

  aboutToAppear(): void { this.vm.archived = this.archived; this.vm.load(this.repository); }
  @Monitor('refreshToken', 'archived')
  onRefresh(): void { this.vm.archived = this.archived; this.vm.load(this.repository); }

  private paper(note: Note): Resource {
    let hash = 0;
    for (let index = 0; index < note.id.length; index++) hash += note.id.charCodeAt(index);
    return hash % 4 === 0 ? $r('app.color.sn_soft') : hash % 4 === 1 ? $r('app.color.sn_paper_yellow')
      : hash % 4 === 2 ? $r('app.color.sn_surface') : $r('app.color.sn_paper_pink');
  }

  build() {
    Column({ space: 20 }) {
      Row({ space: 8 }) {
        Column() {
          PageHeading({ title: this.archived ? '安心保留，随时找回。' : '把想法，留下来。',
            subtitle: this.archived ? '归档保留全部内容。' : `${this.vm.notes.length} 张便签 · 一点一滴，慢慢收集` })
        }.layoutWeight(1)
        Button({ type: ButtonType.Normal }) {
          SymbolGlyph(this.cards ? $r('sys.symbol.list_bullet') : $r('sys.symbol.square_grid_2x2'))
            .fontSize(22).fontColor([$r('app.color.sn_text')])
        }.width(48).height(48).borderRadius(8).backgroundColor($r('app.color.sn_surface'))
          .onClick(() => { this.cards = !this.cards; }).accessibilityText(this.cards ? '切换列表视图' : '切换卡片视图')
      }.width('100%')
      Search({ value: this.vm.query, placeholder: '搜索一点想法…' }).height(48).borderRadius(8)
        .backgroundColor($r('app.color.sn_surface')).fontColor($r('app.color.sn_text'))
        .onChange((value: string) => { this.vm.query = value; }).accessibilityText('搜索便签标题或正文')
      Row() {
        Text(this.archived ? '便签归档' : '全部便签').fontSize(14).fontWeight(FontWeight.Medium).fontColor($r('app.color.sn_text'))
        Blank()
        Text('最近创建').fontSize(12).fontColor($r('app.color.sn_secondary'))
      }.width('100%')
      if (this.vm.loading) {
        LoadingProgress().width(40).layoutWeight(1).color($r('app.color.sn_accent'))
      } else if (this.vm.error) {
        Column() {
          EmptyState({ title: '暂时无法读取', message: this.vm.error, actionLabel: '重试', onAction: () => { this.vm.load(this.repository); } })
        }.layoutWeight(1).justifyContent(FlexAlign.Center)
      } else if (!this.vm.visibleNotes.length) {
        Column() {
          EmptyState({ title: this.vm.query ? '没有找到相关便签' : this.archived ? '归档里还没有便签' : '从一个想法开始',
            message: this.vm.query ? '试试其他关键词。' : this.archived ? '归档的便签可以随时恢复。' : '记下灵感、备忘，或今天想做的事。' })
        }.layoutWeight(1).justifyContent(FlexAlign.Center)
      } else if (this.cards) {
        Grid() {
          Repeat<Note>(this.vm.visibleNotes).each((entry: RepeatItem<Note>) => {
            GridItem() { this.noteCard(entry.item) }
          }).key((note: Note) => note.id).virtualScroll()
        }.columnsTemplate(this.columns === 1 ? '1fr' : '1fr 1fr').columnsGap(12).rowsGap(12)
          .layoutWeight(1).width('100%').scrollBar(BarState.Auto)
      } else {
        List({ space: 12 }) {
          Repeat<Note>(this.vm.visibleNotes).each((entry: RepeatItem<Note>) => {
            ListItem() { this.noteCard(entry.item) }
          }).key((note: Note) => note.id).virtualScroll()
        }.layoutWeight(1).width('100%')
      }
      if (!this.archived) {
        Row() {
          Blank()
          CreateAction({ label: '写一张便签', available: !this.vm.loading && !this.vm.error, onAction: () => this.onEdit('') })
        }.width('100%')
      }
    }.padding({ left: UiTokens.pageInset, right: UiTokens.pageInset, top: 24, bottom: 16 })
      .width('100%').height('100%').backgroundColor($r('app.color.sn_background'))
      .onAreaChange((oldArea: Area, area: Area) => { this.columns = Number(area.width) < 340 ? 1 : 2; })
  }

  @Builder
  private noteCard(note: Note) {
    Button({ type: ButtonType.Normal }) {
      Column({ space: 12 }) {
        Text(note.title.trim() || '未命名便签').fontSize(17).fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.sn_text')).maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis })
        Text(note.text.slice(0, 300) || '还没有正文').fontSize(14).fontColor($r('app.color.sn_secondary'))
          .maxLines(this.cards ? 4 : 2).textOverflow({ overflow: TextOverflow.Ellipsis })
        Blank()
        Row() {
          Text(new Date(note.createdAt).toLocaleDateString()).fontSize(12).fontColor($r('app.color.sn_secondary'))
          if (note.isLocked) { Text(' · 只读').fontSize(12).fontColor($r('app.color.sn_secondary')) }
        }.width('100%')
      }.alignItems(HorizontalAlign.Start).padding(16).width('100%')
        .constraintSize({ minHeight: this.cards ? 188 : 132 })
    }.width('100%').borderRadius(UiTokens.cardRadius).backgroundColor(this.cards ? this.paper(note) : $r('app.color.sn_surface'))
      .onClick(() => this.onEdit(note.id))
  }
}
