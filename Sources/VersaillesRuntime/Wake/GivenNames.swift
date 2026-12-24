/// Who else a sentence may be for: "Rafael, abre o YouTube", "mãe, que horas são", "Ei Siri". To the sound alone some of them
/// are close to the name. The lists are lowercase, without accents, and become sets the first time they are asked.
enum GivenNames {
    /// Whether `words`, normalized, call somebody else: past the greetings, nothing but one or two of the names and of
    /// what people call each other, or any word that is another assistant's.
    static func areCalled(in words: some Collection<String>) -> Bool {
        let called = words.drop(while: greetings.contains)
        return called.contains(where: assistants.contains)
            || (1...2).contains(called.count) && called.allSatisfy { people.contains($0) || forms.contains($0) }
    }

    private static let greetings: Set<String> = ["oi", "ei", "ola", "o", "hey", "hi", "ok"]
    private static let assistants = set(assistantsText)
    /// Not "nessa", "miles", "percy", "sales" nor "man": recognizers also write them for "Versailles".
    private static let people = set(peopleText)
    private static let forms = set(formsText)

    private static func set(_ text: String) -> Set<String> { Set(text.split(whereSeparator: \.isWhitespace).map(String.init)) }

    private static let assistantsText = """
        siri alexa google jarvis cortana gemini bixby chatgpt copilot claude
        """

    private static let formsText = """
        menino menina filho filha amor gente cara mano mae pai querido querida bem galera pessoal honey babe sweetie buddy guys
        kids dude mom dad darling dear irmao irma tio tia avo vo vovo marido esposa mulher namorado namorada primo prima sogra
        sogro criancas bebe cachorro gato vizinho vizinha sindico mum mother father brother sister grandma grandpa wife husband
        baby dog cat son daughter uncle aunt neighbor neighbors professor professora doutor doutora chefe boss doctor teacher
        """

    private static let peopleText = """
        adam adriana adriano afonso alan ale alex alexander alexandre alice aline alison allison ally amanda amy ana anderson
        andre andrea andreia andrew andy angela angie ann anna anne annie anthony antonia antonio aparecida arthur artur ashley
        augusto austin barbara basil beatriz becca becky bel ben benjamin benson bernardo beth beto bia bianca bill billy bob
        bobby brad brandon brian bruna bruno bryan caio caleb camila carla carlos carol carolina catherine cathy cecilia celia
        cesar charles charlie chico chloe chris christina christine christopher chuck claire clara claudia claudio cole connor
        craig cristiano cristina daisy dan dani daniel daniela danny dave davi david dean debora denise diane diego diogo drew
        duarte duda dudu dylan ed eddie edson edu eduarda eduardo edward elaine eliane elijah elisa elizabeth ella ellie emanuel
        emily emma enzo eric erika ester ethan evan evelyn fabio fatima fe felipe fernanda fernando filipe flavio frances
        francis francisca francisco frank fred gabi gabriel gabriela gary gavin george giovana gisele giselle gloria goncalo
        grace grant greg gregory guga gui guilherme gustavo gwen hannah harry heitor helen helena heloisa henrique henry holly
        hope hunter ian igor ines isaac isabel isabela isabelle ivan jack jackie jacob jake james jane janet jaqueline jarvis
        jason jeff jefferson jeffrey jen jennifer jenny jeremy jerry jess jesse jessica jim jimmy joan joana joao joaquim joe
        joey john jon jonathan jordan jorge jose joseph josh joshua joyce judy julia juliana julie julio junior justin karen
        karina kate katherine kathleen kathy katie kaua kelly ken kenneth kenny kevin kim kimberly kyle lais larissa larry laura
        lauren leandro leo leonard leonardo leticia lewis liam lili lily linda lisa livia liz lizzie lorena lorenzo lu luana
        lucas lucia luciana luciano lucy luis luisa luiz luiza luke luna madison maggie malu manoela manuel manuela marcel
        marcela marcelle marcelo marcia marcio marcos marcus margaret mari maria mariana marie marina mario marisa mark marta
        martha martim martin mary mason mateus matheus matt matthew mauricio max megan melissa mia michael michel michele
        michelle miguel mike molly monica murilo nancy nanda nando natalia natalie nate nathan nati neil nelson nicholas nick
        nicolas nicole nikki noah oliver olivia ollie oscar otavio owen paloma pat pati patricia patrick patty paul paula paulo
        pedro pete peter phil philip priscila rach rachel rafa rafael rafaela ralph raquel ray raymond rebeca rebecca renata
        renato ricardo rich richard rita rob robert roberta roberto rodrigo roger rogerio ron ronaldo rosa rosana rose rosie
        ross rubens ruby rui russ russell ryan sabrina sally sam samantha sammy samuel sandra sandy sara sarah scott sean
        sebastiao sergio sharon shaun silvia simon simone sofia sophia sophie spencer stacy stella steph stephen steve steven
        sue susan susie tais tania tati tatiana teo teresa thais theo theresa thiago thomas tiago tim timothy tina toby tom
        tomas tommy tonho toninho tony tracy travis trevor tyler vagner valeria vanda vanessa vera veronica vicente vicki vicky
        victor victoria vince vincent vinicius vitor vitoria vivi viviane warren wendy wesley will william wilson yasmin zach
        zachary ze zeca zoe
        """
}
