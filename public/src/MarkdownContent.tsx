import { Link } from 'react-router-dom'
import Markdown from 'react-markdown'
import type { Components } from 'react-markdown'
import remarkGfm from 'remark-gfm'
import './MarkdownContent.css'

type MarkdownContentProps = {
  body: string
  resolveLink?: (href: string) => string
  components?: Components
}

export default function MarkdownContent({ body, resolveLink, components }: MarkdownContentProps) {
  return (
    <div className="markdown-body">
      <Markdown
        remarkPlugins={[remarkGfm]}
        skipHtml
        components={{
          a: ({ href, title, children }) => {
            const destination = href && resolveLink ? resolveLink(href) : href
            const external = /^(https?:)?\/\//i.test(destination ?? '')
            if (destination?.startsWith('/') && !external) {
              return <Link to={destination} title={title}>{children}</Link>
            }
            return <a href={destination} title={title} target={external ? '_blank' : undefined} rel={external ? 'noopener noreferrer' : undefined}>{children}</a>
          },
          table: ({ children }) => <div className="overflow-x-auto"><table>{children}</table></div>,
          ...components,
        }}
      >
        {body}
      </Markdown>
    </div>
  )
}
